# frozen_string_literal: true

#
# Combat Tracker - Main interface for combat event processing
# Integrates with Lich's game processing to track damage, wounds, and status effects
#

require_relative 'parser'
require_relative 'processor'
require_relative 'async_processor'
require_relative 'messages'
require_relative '../../common/events'
require_relative '../../common/db_store'

module Lich
  module Gemstone
    module Combat
      # Combat tracking system
      #
      # Main interface for the combat tracking system. Integrates with Lich's
      # downstream hooks to process game output and track combat events.
      #
      # Features:
      # - Damage tracking and HP estimation
      # - Wound/injury tracking by body part
      # - Status effect tracking with auto-expiration
      # - UCS (Unarmed Combat System) support
      # - Async processing for performance
      # - Automatic creature registry cleanup
      #
      # @example Enable tracking
      #   Combat::Tracker.enable!
      #   Combat::Tracker.configure(track_wounds: true, track_statuses: true)
      #
      # @example Get statistics
      #   stats = Combat::Tracker.stats
      #   respond "Active threads: #{stats[:active]}"
      #
      module Tracker
        @enabled = false
        @settings = {}
        @async_processor = nil
        # Serialises reading-and-enqueueing a chunk against replacing the
        # async worker, so a reload never strands a chunk on the old queue.
        @reload_lock = Mutex.new
        @buffer = []
        @initialized = false
        @source_sequence = 0
        @buffer_source = nil
        @buffer_source_invalid = false
        # Thread count to restore when debug mode is turned off. Deliberately
        # an ivar rather than a setting: `configure` persists settings to
        # DB_Store, so stashing it there would write max_threads: 0 to disk
        # and leave the character parsing inline forever if debug were never
        # cleanly disabled.
        @pre_debug_threads = nil

        # Default settings for combat tracking
        DEFAULT_SETTINGS = {
          enabled: false,           # Disabled by default, user must enable
          track_damage: true,
          track_wounds: true,
          track_statuses: true,
          track_ucs: true,          # Track UCS (position, tierup, smite)
          emit_attacks: false,      # Emit whole parsed events (:attack blob) for recorder-class subscribers
          max_threads: 2,           # Keep threading for performance
          debug: false,
          buffer_size: 200,         # Increase for large combat chunks
          fallback_max_hp: 350      # Default max HP when template unavailable
        }.freeze

        # Settings this tracker no longer reads. Dropped from persisted
        # settings on load so they neither linger in stats nor get re-saved.
        # Creature registry retention now lives on the registry itself:
        # Creature.configure(cleanup_max_age:).
        RETIRED_SETTINGS = %i[cleanup_interval cleanup_max_age].freeze

        class << self
          attr_reader :settings, :buffer

          # Subscribe to parsed combat events. Every event is the topic
          # combat.<type> on Lich::Common::Events; this is the same as
          # Events.on('combat.damage') with the Symbol types spelled for you.
          # Message events (:disarm_seen, :ambusher, :bolted ... see
          # Combat::Messages) subscribe the same way and need the tracker
          # neither enabled nor scanning creatures: their hook goes up with
          # the first subscription.
          #
          # Contract for subscribers:
          #   - Callbacks may run on AsyncProcessor worker threads. They must be
          #     cheap and non-blocking, and must NEVER send game commands (fput /
          #     Spell#cast / PSMS.use) - queue work for your own script thread.
          #   - A raising subscriber is isolated and logged; it never breaks other
          #     subscribers or the processor.
          #
          # Event types (topic combat.<type>) and payloads (all include :id, :name of the creature):
          #   :damage     { id:, name:, attack:, amount: }
          #   :wound      { id:, name:, attack:, location:, body_part:, rank: }
          #   :fatal_crit { id:, name:, attack:, location: }
          #   :status     { id:, name:, status:, action: :add | :remove }
          #   :ucs        { id:, name:, kind: :position|:position_inbound|:tierup|:smite_on|:smite_off, value:, tier: }
          #                 (:position_inbound = the creature's tier against US,
          #                 per-swing metadata printed inside its UCS attack block.
          #                 tier: 1..3 for decent/good/excellent on the two position
          #                 kinds, nil otherwise - the numeric form the recorder keeps)
          #   :spell_loss { id:, name:, spell:, spell_name:, cause: } - a spell
          #                 wearing off the subject (creature OR player in view;
          #                 player ids are negative, id is nil in plain-text logs).
          #                 cause: :dispel (a dispel-family flare struck this
          #                 chunk), :death (subject already known dead - stack
          #                 cleanup, not meaningful expiry), or nil (natural
          #                 expiry, or cause not visible in this chunk)
          #   :recorded_attack { protocol:, recorder_id:, database:, file_identity:,
          #                      session_id:, attack_id:, source: } - emitted by
          #                 Combat::Recorder only after the complete attack transaction
          #                 commits. Local observers can use the opaque IDs and trusted
          #                 local database identity to read that exact row. source is
          #                 validated ingestion provenance when available, otherwise nil.
          #
          # Message events (defs/messages.rb, delivered by Combat::Messages; every
          # payload also carries :raw, the line). Scanned only while subscribed:
          #   :disarm_seen  { kind: :recover|:telekinetic_recover|:recover_weapon_webbing, noun: }
          #   :sanctum_transform { noun: }
          #   :itchy_curse, :infected_wound, :entangled   {}
          #   :hive_trap    { kind: :apparatus|:ground }
          #   :ambusher     { noun: }  (nil for the shadowy figure)
          #   :bolted       {}
          #   :rooted / :unrooted  { id: } (the snake's), :item_limit {}
          #   :bless_shrugged / :bless_expired  { id:, noun: }
          #   :arrow_stuck  { id:, where: }, :aiming { where: } (nil when cleared),
          #   :bond_return  { what: }
          #   :haze_703 / :rebuke_1614  { id:, on: }, :swift_justice { charges: },
          #   :arcane_reflex { active: }, :weapon_reaction { reaction: }
          #
          #
          # @example
          #   Combat::Tracker.on(:damage) { |topic, data| queue << data }
          #   Combat::Tracker.on(:damage, name: 'mybar') { ... } # idempotent
          # @param persist [Boolean] keep the subscription after the calling
          #   script dies (default: removed with the script)
          # @return [String] subscription name; pass to {off} to unsubscribe
          def on(*types, name: nil, persist: false, &block)
            types = [:any] if types.empty?
            topics = types.map { |t| t.to_sym == :any ? 'combat.*' : "combat.#{t}" }
            Lich::Common::Events.on(*topics, name: name, persist: persist, &block)
          end

          # Unsubscribe by the name returned from {on} (or the block given to it).
          def off(name_or_block)
            Lich::Common::Events.off(name_or_block)
          end

          # Binding-only observation. Never initializes/enables the tracker or
          # stamps delayed parser work. Game.thread is the stream parser owner.
          # @return [Hash, nil] frozen connection/game/character/room binding,
          #   or nil when unavailable or changed during observation; not a receipt
          #   timestamp or proof that any combat event belongs to this context
          def observation_context
            first = observation_binding
            return nil unless first && first == observation_binding

            first.freeze
          rescue StandardError
            nil
          end

          # Check if combat tracking is enabled
          #
          # Lazily initializes on first check if not already initialized.
          #
          # @return [Boolean] true if tracking is active
          def enabled?
            # Before login data is available we can't load per-character
            # settings; report disabled instead of sleeping on the caller's
            # thread (the background init thread completes setup once ready).
            return false unless @initialized || xmldata_ready?

            initialize! unless @initialized
            @enabled && @settings[:enabled]
          end

          # Enable combat tracking
          #
          # Initializes the processor, loads settings, and adds downstream hook.
          # Persists enabled state to DB.
          #
          # @return [void]
          def enable!
            return if @enabled

            initialize! unless @initialized
            @enabled = true
            @settings[:enabled] = true # Force enabled in settings
            save_settings # Persist enabled state
            @reload_lock.synchronize { initialize_processor }
            # Moves made while tracking was off were never seen: start the
            # running spells and their room afresh (the new worker is idle).
            Processor.forget_running_spells!
            add_downstream_hook

            respond "[Combat] Combat tracking enabled" if debug?
          end

          # Disable combat tracking
          #
          # Shuts down the processor, removes hooks, and persists disabled state.
          #
          # @return [void]
          def disable!
            return unless @enabled

            initialize! unless @initialized
            @enabled = false
            @settings[:enabled] = false
            save_settings # Persist disabled state
            remove_downstream_hook
            # Same race as reload_defs!: a chunk that read the worker before
            # this drains it must not land behind the shutdown sentinel.
            @reload_lock.synchronize { shutdown_processor }

            respond "[Combat] Combat tracking disabled" if debug?
          end

          # Debug levels, in the order they were introduced. `true` is kept
          # as an alias for :verbose so settings saved before levels existed
          # still resolve.
          DEBUG_LEVELS = %i[summary verbose].freeze

          # Check if debug mode is enabled, or whether a specific level is.
          #
          # Called bare it returns the active level (truthy), which keeps every
          # existing `if Tracker.debug?` guard working unchanged.
          #
          # @param level [Symbol, nil] :verbose or :summary to test one level
          # @return [Symbol, Boolean, nil] active level, or whether `level` is on
          def debug?(level = nil)
            current = @settings[:debug] || $combat_debug
            current = :verbose if current == true
            return current unless level

            current == level
          end

          # Enable debug logging
          #
          # Forces inline processing (max_threads: 0) for the duration, so
          # debug output appears in true order relative to the game text
          # instead of interleaving from the async worker.
          #
          # @param level [Symbol] :verbose for the line-by-line parse trace,
          #   :summary for one line per persisted event
          # @return [void]
          def enable_debug!(level = :verbose)
            level = :verbose if level == true
            unless DEBUG_LEVELS.include?(level)
              respond "[Combat] Unknown debug level #{level.inspect} (expected #{DEBUG_LEVELS.map(&:inspect).join(' or ')})"
              return
            end

            initialize! unless @initialized
            # Only capture on the first enable - a second call while already
            # in debug would otherwise record the forced 0 as the value to
            # restore, stranding the character inline.
            @pre_debug_threads = @settings[:max_threads] unless debug?
            configure(debug: level, enabled: true, max_threads: 0)
            respond "[Combat] Debug mode enabled (#{level}, inline processing)"
          end

          # Disable debug logging
          #
          # Restores the thread count debug mode took over.
          #
          # @return [void]
          def disable_debug!
            initialize! unless @initialized
            restore = @pre_debug_threads || DEFAULT_SETTINGS[:max_threads]
            @pre_debug_threads = nil
            configure(debug: false, max_threads: restore)
            respond "[Combat] Debug mode disabled (max_threads: #{restore})"
          end

          # Set fallback HP value for creatures without templates
          #
          # @param hp_value [Integer] Default max HP value
          # @return [void]
          def set_fallback_hp(hp_value)
            configure(fallback_max_hp: hp_value.to_i)
            respond "[Combat] Fallback max HP set to #{hp_value}"
          end

          def fallback_hp
            initialize! unless @initialized
            @settings[:fallback_max_hp]
          end

          # Process a chunk of game lines
          #
          # Filters for combat-relevant lines and processes them. Creature
          # registry housekeeping is not done here: the registry sweeps
          # itself on a wall-clock throttle (CreatureBase::ClassMethods#housekeep),
          # so it stays bounded whether or not tracking is enabled.
          #
          # @param chunk [Array<String>] Game lines to process
          # @param source [Hash, nil] optional ingestion context forwarded to the
          #   processor; omission preserves the legacy unverified-source path
          # @return [void]
          def process(chunk, source: nil)
            return unless enabled?
            return if chunk.empty?

            # Quick filter - only process if combat-related content present
            return unless chunk.any? { |line| combat_relevant?(line) }

            # Read the worker and enqueue as one step, under the lock
            # reload_defs! takes around the swap: without it a chunk read
            # @async_processor, then the reload drained and replaced that
            # worker, and the push landed behind the shutdown sentinel of a
            # queue nothing would drain again. The lock spans the push, not
            # the parse -- that stays on the worker thread.
            handled = @reload_lock.synchronize do
              # Re-checked under the lock: a chunk that passed the check
              # above and then parked here through a disable! must not
              # come out the other side and parse.
              next :disabled unless enabled?

              @async_processor&.tap { |w| w.process_async(chunk, source: source) }
            end
            return if handled

            # No async worker configured (max_threads <= 0): parse inline,
            # outside the lock, so a reload never waits on a parse.
            Processor.process(chunk, source: source)
          end

          # Single compiled filter for combat-relevant content. One regex scan
          # replaces ~11 include? calls plus a regex per line; alternation of
          # literals compiles to an efficient multi-substring search.
          COMBAT_RELEVANT_PATTERN = Regexp.union(
            'points of damage',
            ' damage!', # roll-based short form ("... 6 damage!")
            # has no "points of" - chunks holding
            # only these were dropped entirely
            '<pushBold/>',              # Creatures
            "<nav rm=",                 # A move: forgets running spells
            '**',                       # Flares
            'AS:',                      # Attack rolls
            'swing', 'thrust', 'cast', 'gesture',
            'positioning against',      # UCS position
            'vulnerable to a followup', # UCS tierup
            'crimson mist'              # UCS smite
          ).freeze

          COMBAT_RESOLUTION_PATTERN = /\b(?:hit|miss|parr|block|dodge)\b/i.freeze

          # The closing line of a sequence (a running spell, a volley, a
          # multi-strike). It names no creature and carries no combat word,
          # so a chunk holding only it was dropped and the spell ran its full
          # window in the processor (GS4 logs 2026-11: 9 of 11 volley, 4 of 4
          # Sandstorm, 4 of 8 Meteor Swarm closing chunks).
          #
          # @param line [String]
          # @return [Boolean]
          def closing_line?(line)
            !Definitions::Sequences.parse_end(line).nil?
          end

          # Check if line contains combat-relevant content
          #
          # Quick filter to avoid processing non-combat lines.
          #
          # @param line [String] Game line to check
          # @return [Boolean] true if line may contain combat events
          def combat_relevant?(line)
            COMBAT_RELEVANT_PATTERN.match?(line) || COMBAT_RESOLUTION_PATTERN.match?(line) ||
              Definitions::Attacks.running_round_line?(line) || closing_line?(line) ||
              Processor.cast_memory_line?(line)
          end

          # Update tracker settings
          #
          # Merges new settings with existing ones and persists to Lich settings.
          # Reinitializes processor if thread count changes.
          #
          # @param new_settings [Hash] Settings to update
          # @option new_settings [Boolean] :enabled Enable/disable tracking
          # @option new_settings [Boolean] :track_damage Track damage
          # @option new_settings [Boolean] :track_wounds Track wounds/injuries
          # @option new_settings [Boolean] :track_statuses Track status effects
          # @option new_settings [Boolean] :track_ucs Track UCS data
          # @option new_settings [Integer] :max_threads Thread pool size
          # @option new_settings [Boolean] :debug Enable debug logging
          # @return [void]
          def configure(new_settings = {})
            initialize! unless @initialized
            @settings.merge!(new_settings)

            # Save to Lich settings system for persistence
            save_settings

            # Reinitialize processor if thread count changed
            if new_settings.key?(:max_threads)
              # Under the ingestion lock so a chunk arriving mid-swap goes to
              # the new worker rather than behind the old one's sentinel.
              @reload_lock.synchronize do
                shutdown_processor
                initialize_processor
              end
            end

            respond "[Combat] Settings updated: #{@settings}" if debug?
          end

          # Get processing statistics
          #
          # @return [Hash] Stats including :enabled, :buffer_size, :settings, :active, :total
          def stats
            return { enabled: false } unless enabled?

            base_stats = {
              enabled: true,
              buffer_size: @buffer.size,
              settings: @settings
            }

            if @async_processor
              base_stats.merge(@async_processor.stats)
            else
              base_stats.merge(active: 0, total: 0)
            end
          end

          # Hot-reloads the combat definitions with the player's supplement
          # file (DATA_DIR/combat/defs.yaml) re-read: the in-session path
          # after editing that file, equivalent to `;hmr combat/defs/` but
          # quiet. The async worker is drained first so no chunk is mid-parse
          # while the tables rebind, then restarted if tracking is on.
          #
          # @return [Array<String>] the def files that reloaded cleanly
          def reload_defs!
            reloaded = nil
            # Ingestion parks on this lock for the drain and the swap, so a
            # chunk arriving mid-reload is enqueued on the NEW worker rather
            # than stranded behind the old one's shutdown sentinel. The
            # drain is bounded by the queue it is already draining.
            @reload_lock.synchronize do
              was_running = !@async_processor.nil?
              shutdown_processor
              reloaded = Definitions::Supplements.reload_defs!(notify: false)
              initialize_processor if was_running && enabled?
            end
            # Subscribers to :definitions_reloaded run here, after the lock is
            # released: under it, a slow handler would stall the game-stream
            # hook thread for its duration, and one that called back into
            # reload_defs! would hit recursive locking.
            Definitions::Supplements.notify_reloaded(reloaded)
            respond "[Combat] Reloaded #{reloaded.size} def files; supplements: #{Definitions::Supplements.summary}" if debug?
            reloaded
          end

          private

          # A room/stream change can occur inside one input string BEFORE our
          # hook sees it, because XML parsing runs first. Such fragments cannot
          # safely be labelled with their post-parse room. Ordinary links,
          # pushBold/popBold and prompt delimiters are intentionally allowed.
          SOURCE_TRANSITION = /<\/?(?:pushStream|popStream|clearStream|streamWindow|compDef|compass|app|nav)\b|<(?:component|style)\b[^>]*\bid=['"]room|<[^>]*\z/i.freeze
          ROOM_ROSTER_REFRESH = /\A<component id=(['"])room (?:objs|players)\1>(?:(?!<\/?component\b).)*<\/component>\s*\z/m.freeze

          # The processor already discards component lines. A complete roster
          # refresh does not change XMLParser's room epoch, so keep it out of
          # the combat buffer rather than invalidating the next real attack.
          # Mixed, nested, split and transition-bearing fragments remain guarded.
          def room_roster_refresh?(server_string)
            ROOM_ROSTER_REFRESH.match?(server_string) &&
              !SOURCE_TRANSITION.match?(server_string.sub(/\A<component[^>]*>/, ''))
          end

          # Read the current parser owner and XML character/room identity.
          # @return [Hash, nil] scalar binding, or nil if identity is unavailable
          # @api private
          def observation_binding
            thread = Game.thread if defined?(Game) && Game.respond_to?(:thread)
            return nil unless thread.is_a?(Thread) && thread.alive?

            game, character, epoch = XMLData.game, XMLData.name, XMLData.room_count
            return nil unless game.is_a?(String) && !game.empty? && character.is_a?(String) && !character.empty? && epoch.is_a?(Integer) && epoch >= 0

            { connection_id: thread.object_id, game: game.dup.freeze,
              character: character.dup.freeze, room_epoch: epoch }
          end

          # Attach receipt provenance only to unambiguous main-stream fragments.
          # @param server_string [String] fragment currently handled by the hook
          # @return [Hash, nil] frozen ingestion source, or nil for ambiguous data
          # @api private
          def ingest_source(server_string)
            context = observation_context
            @source_sequence = (@source_sequence || 0) + 1
            return nil unless context && Game.thread.equal?(Thread.current) && XMLData.in_stream == false && !SOURCE_TRANSITION.match?(server_string)
            received_at = Game.current_ingress_time
            return nil unless received_at.is_a?(Numeric) && received_at.real? && received_at.finite? && received_at >= 0

            context.merge(sequence: @source_sequence, received_at: received_at).freeze
          rescue StandardError
            nil
          end

          def load_settings
            # Load from DB_Store with per-character scope
            scope = "#{XMLData.game}:#{XMLData.name}"
            stored_settings = Lich::Common::DB_Store.read(scope, 'lich_combat_tracker')
            @settings = DEFAULT_SETTINGS.merge(stored_settings.reject { |key, _| RETIRED_SETTINGS.include?(key.to_sym) })
          end

          def save_settings
            # Save current settings to DB_Store with per-character scope
            scope = "#{XMLData.game}:#{XMLData.name}"
            Lich::Common::DB_Store.save(scope, 'lich_combat_tracker', @settings)
          end

          def initialize_processor
            # max_threads <= 0 means process inline on the hook thread
            # (debugging aid); otherwise use the ordered async worker so
            # parsing never delays the game stream.
            return unless @settings[:max_threads] > 0
            @async_processor = AsyncProcessor.new(@settings[:max_threads])
          end

          def shutdown_processor
            return unless @async_processor
            @async_processor.shutdown
            @async_processor = nil
          end

          def add_downstream_hook
            @hook_id = 'Combat::Tracker::downstream'

            segment_buffer = proc do |server_string|
              next server_string if room_roster_refresh?(server_string)

              incoming_source = ingest_source(server_string)
              if @buffer.empty?
                @buffer_source, @buffer_source_invalid = incoming_source, incoming_source.nil?
              elsif !incoming_source || !@buffer_source ||
                    !%i[connection_id game character room_epoch].all? { |key| incoming_source[key] == @buffer_source[key] }
                @buffer_source_invalid = true
              end
              @buffer << server_string

              # Process on prompt (natural break in game flow)
              if server_string.include?('<prompt time=')
                chunk = @buffer.slice!(0, @buffer.size)
                source = @buffer_source_invalid ? nil : @buffer_source
                @buffer_source, @buffer_source_invalid = nil, false

                # Check if THIS chunk contains creatures (no persistent state).
                # Substring checks are equivalent to the old backtracking regex
                # for gating purposes and far cheaper per line.
                # ...or an environmental / self-inflicted tick, which names no
                # creature at all (frigid wind, thorn-bow recoil), or a later
                # round of a running spell that links none (a Sandstorm surge),
                # or a move, which forgets the running spells even into an
                # empty room (the processor finds no events there), or the line
                # that ends a running spell, which often arrives alone ("The
                # sandstorm blows itself out", "The air clears as the deadly
                # volley of arrows abates.").
                if chunk.any? { |line|
                  (line.include?('<pushBold/>') && line.include?('<a exist=')) ||
                  Definitions::Attacks.attackerless_line?(line) ||
                  Definitions::Attacks.running_round_line?(line) ||
                  line.include?('<nav rm=') ||
                  closing_line?(line) ||
                  Processor.cast_memory_line?(line)
                }
                  process(chunk, source: source) unless chunk.empty?
                  respond "[Combat] Processed chunk with creatures (#{chunk.size} lines)" if debug?
                else
                  respond "[Combat] Discarded non-combat chunk (#{chunk.size} lines)" if debug?
                end
              end

              # Prevent buffer overflow
              if @buffer.size > @settings[:buffer_size]
                @buffer.shift(@buffer.size - @settings[:buffer_size])
                @buffer_source_invalid = true
              end

              server_string
            end

            DownstreamHook.add(@hook_id, segment_buffer, persist: true) # tracker manages its own removal
          end

          def remove_downstream_hook
            DownstreamHook.remove(@hook_id) if @hook_id
            @hook_id = nil
            @buffer.clear
            @buffer_source, @buffer_source_invalid = nil, false
          end

          # Initialize tracker from saved settings
          #
          # Reads settings from DB and auto-enables if previously enabled.
          # Called lazily on first access when XMLData is available.
          #
          # @return [void]
          # True once XMLData has game and character name (settings scope)
          def xmldata_ready?
            !XMLData.game.nil? && !XMLData.game.empty? && !XMLData.name.nil? && !XMLData.name.empty?
          end

          def initialize!
            return if @initialized

            # Wait until XMLData is ready (avoid wrong scope)
            sleep 0.1 until xmldata_ready?

            @initialized = true
            load_settings
            # A relog always reflects the current supplement file: the def
            # tables were assembled at require time, so if the file changed
            # since, rebuild them now (no-op when it has not).
            Definitions::Supplements.reload_defs! if Definitions::Supplements.stale?

            # Auto-enable if settings indicate it was previously enabled
            if @settings[:enabled]
              @enabled = true
              initialize_processor
              add_downstream_hook
              respond "[Combat] Auto-enabled combat tracking from saved settings" if debug?
            end
          end
        end

        # Trigger initialization check in a background thread
        Thread.new { initialize! }
      end
    end
  end
end
