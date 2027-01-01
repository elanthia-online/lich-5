# frozen_string_literal: true

require 'tempfile'
require 'json'
require 'fileutils'
require 'fiddle'
require 'fiddle/import'
require 'open3'
require 'os'
require 'monitor'
require 'socket'
require 'securerandom'
require 'set' # rubocop:disable Lint/RedundantRequireStatement -- needed when this file is loaded directly on Ruby < 3.2
require_relative '../util/deep_freeze'

# Define the ABI predicate before the top-level Win32 binding guard that uses it;
# the main Frontend implementation continues in the module reopening below.
module Lich
  module Common
    module Frontend
      PLATFORM_KEYS = %i[darwin linux windows unsupported].freeze
      CAPABILITY_VOCABULARY = %i[xml gsl streams mono room_window sentinel room_element game_links double_bold script_list].freeze
      BUILT_IN_DEFINITION_FILES = [
        %w[stormfront wrayth],
        %w[profanity profanity],
        %w[genie genie],
        %w[frostbite frostbite],
        %w[suks suks],
        %w[wizard wizard],
        %w[avalon avalon],
        %w[saga saga]
      ].freeze
      BUILT_IN_FRONTEND_IDS = BUILT_IN_DEFINITION_FILES.map(&:first).freeze

      # Native user32 bindings require a Windows MRI ABI, not merely a Windows host.
      # @return [Boolean]
      def self.native_windows_runtime?
        OS.host_os.to_s.match?(/mingw|mswin/i)
      end
    end
  end
end

# Windows API modules for frontend PID detection and window focus.
# Keep this narrower than Frontend.windows_platform?: these direct Fiddle
# bindings are supported by native mingw/mswin Ruby, not every Windows-like
# compatibility runtime recognized for executable discovery.
if Lich::Common::Frontend.native_windows_runtime?
  unless defined?(::Win32Enum)
    module ::Win32Enum
      extend Fiddle::Importer
      dlload 'user32.dll'
      extern 'int EnumWindows(void*, long)'
      extern 'int IsWindowVisible(void*)'
      extern 'int GetWindowThreadProcessId(void*, void*)'
    end
  end

  unless defined?(::WinAPI)
    module ::WinAPI
      extend Fiddle::Importer
      dlload 'user32.dll'
      extern 'int EnumWindows(void*, long)'
      extern 'int GetWindowThreadProcessId(void*, void*)'
      extern 'int IsWindowVisible(void*)'
      extern 'int SetForegroundWindow(void*)'
    end
  end
end

module Lich
  module Common
    module Frontend
      @session_file = nil
      @session_file_mutex = Mutex.new
      @session_hostname = nil
      @session_writer_token = nil
      @tmp_session_dir = File.join Dir.tmpdir, "simutronics", "sessions"
      @frontend_pid = nil
      @launched_pid = nil
      @pid_mutex = Mutex.new
      ORIGIN_SENTINEL = "\x1f"

      def self.deep_copy(value)
        case value
        when Hash
          value.each_with_object({}) { |(key, item), copy| copy[key] = deep_copy(item) }
        when Array
          value.map { |item| deep_copy(item) }
        else
          value.dup
        end
      end
      private_class_method :deep_copy

      # --- Frontend Registry -------------------------------------
      # Each registered frontend has:
      #   - capabilities: Set of symbols (e.g., :xml, :streams, :mono)
      #   - metadata: Hash of additional data (e.g., client_string)
      #
      # This registry-based approach allows adding new frontends via
      # configuration without modifying the controller code.
      @registry = {}
      @aliases = {}
      @definitions = {}
      @registry_monitor = Monitor.new

      # Serializes registry reads and writes. Monitor is intentionally
      # reentrant because public catalog methods call one another.
      #
      # @param block [Proc] registry operation
      # @yield registry operation
      # @return [Object] block result
      # @api private
      def self.registry_synchronize(&block)
        @registry_monitor.synchronize(&block)
      end
      private_class_method :registry_synchronize

      # Registers a frontend with its capabilities and metadata.
      # @param name [Symbol, String] The name of the frontend (e.g., :wrayth)
      # @param capabilities [Array<Symbol>] A list of capabilities (e.g., [:xml, :streams])
      # @param metadata [Hash] Additional data (e.g., { client_string: "..." })
      # @return [void]
      def self.register(name, capabilities: [], metadata: {})
        registry_synchronize do
          key = name.to_s.downcase
          raise ArgumentError, 'frontend name must not be empty' if key.empty?

          aliases = Array(metadata[:aliases]).map { |alias_name| alias_name.to_s.downcase }
          settings_owned = Array(@user_frontend_ids)
          if settings_owned.include?(key) || aliases.any? { |alias_name| settings_owned.include?(alias_name) }
            raise ArgumentError, "frontend identifier is managed by user settings: #{key}"
          end

          entry = (@registry[key] ||= { capabilities: Set.new, metadata: {} })
          entry[:capabilities].merge(capabilities.map(&:to_sym))
          entry[:metadata].merge!(deep_copy(metadata))
          aliases.each { |alias_name| @aliases[alias_name] = key }
          @definitions.delete(key)
          nil
        end
      end

      # Returns the capabilities users may declare for custom frontends.
      # Runtime-only implementation details are deliberately excluded.
      # @return [Array<Symbol>]
      def self.capability_vocabulary
        CAPABILITY_VOCABULARY
      end

      # Returns the stable identifiers owned by Lich's built-in catalog.
      # User configuration may override only explicitly supported launch fields;
      # it cannot replace built-in identity, protocol capabilities, or defaults.
      # @return [Array<String>]
      def self.built_in_frontends
        BUILT_IN_FRONTEND_IDS
      end

      # Returns whether an identifier is available for a settings-owned custom
      # frontend. An identifier already owned by the current settings document
      # remains available so reloads can replace it without colliding with
      # themselves. Registry entries and aliases owned elsewhere are reserved.
      #
      # @param frontend_name [String, Symbol]
      # @return [Boolean]
      def self.user_definition_id_available?(frontend_name)
        registry_synchronize do
          key = frontend_name.to_s.downcase
          next false if key.empty?
          next true if Array(@user_frontend_ids).include?(key)

          !@registry.key?(key) && !@aliases.key?(key)
        end
      end

      # Replaces the complete process-local user configuration in one operation.
      # Built-ins are restored from their sealed defaults before launch-only
      # overrides are applied, and custom definitions from an earlier load are
      # removed before the new set is registered.
      #
      # FrontendSettings owns validation and persistence. This method is the
      # narrow application seam that keeps catalog reloads deterministic.
      #
      # @param built_in_overrides [Hash<String, Hash>]
      # @param custom_definitions [Hash<String, Hash>]
      # @return [void]
      def self.replace_user_configuration!(built_in_overrides:, custom_definitions:)
        registry_synchronize do
          raise 'built-in frontend catalog has not been sealed' unless @built_in_registry

          snapshot = {
            registry: deep_copy(@registry),
            aliases: deep_copy(@aliases),
            definitions: @definitions.dup,
            user_frontend_ids: Array(@user_frontend_ids).dup
          }

          begin
            replace_user_configuration_unlocked!(
              built_in_overrides: built_in_overrides,
              custom_definitions: custom_definitions
            )
          rescue StandardError
            @registry = snapshot[:registry]
            @aliases = snapshot[:aliases]
            @definitions = snapshot[:definitions]
            @user_frontend_ids = snapshot[:user_frontend_ids]
            raise
          end
        end
      end

      # Applies validated user configuration while the registry monitor is held.
      # The public wrapper snapshots state first so an invalid replacement rolls
      # back completely.
      #
      # @param built_in_overrides [Hash<String, Hash>]
      # @param custom_definitions [Hash<String, Hash>]
      # @return [void]
      # @api private
      def self.replace_user_configuration_unlocked!(built_in_overrides:, custom_definitions:)
        collisions = custom_definitions.keys.reject { |frontend_id| user_definition_id_available?(frontend_id) }
        unless collisions.empty?
          raise ArgumentError, "custom frontend identifier is already registered: #{collisions.join(', ')}"
        end

        previous_user_frontend_ids = Array(@user_frontend_ids)
        previous_user_frontend_ids.each { |frontend_id| @registry.delete(frontend_id) }
        @user_frontend_ids = []

        BUILT_IN_FRONTEND_IDS.each do |frontend_id|
          @registry[frontend_id] = deep_copy(@built_in_registry.fetch(frontend_id))
        end
        @aliases.delete_if do |_alias_name, target|
          previous_user_frontend_ids.include?(target) || BUILT_IN_FRONTEND_IDS.include?(target)
        end
        @aliases.merge!(deep_copy(@built_in_aliases))

        built_in_overrides.each do |frontend_id, override|
          metadata = @registry.fetch(frontend_id)[:metadata]
          metadata[:configured_executable] = override[:executable] if override[:executable]
          metadata[:additional_arguments] = deep_copy(override[:arguments]) if override[:arguments]
        end

        custom_definitions.each do |frontend_id, custom|
          raise ArgumentError, "cannot replace built-in frontend: #{frontend_id}" if BUILT_IN_FRONTEND_IDS.include?(frontend_id)

          register(
            frontend_id,
            capabilities: custom.fetch(:capabilities),
            metadata: {
              display_name: custom.fetch(:label),
              gui_selectable: true,
              gui_platforms: %i[darwin windows linux],
              launcher_adapter: :custom,
              launch_command: custom.fetch(:command),
              launch_directory: custom[:directory],
              additional_arguments: deep_copy(custom.fetch(:arguments))
            }.compact
          )
          @user_frontend_ids << frontend_id
        end

        @definitions.clear
        nil
      end
      private_class_method :replace_user_configuration_unlocked!

      # Captures immutable built-in defaults after all built-ins are registered.
      # @return [void]
      def self.seal_built_in_catalog!
        registry_synchronize do
          @built_in_registry = BUILT_IN_FRONTEND_IDS.each_with_object({}) do |frontend_id, result|
            result[frontend_id] = deep_copy(@registry.fetch(frontend_id))
          end
          @built_in_aliases = @aliases.select do |_alias_name, frontend_id|
            BUILT_IN_FRONTEND_IDS.include?(frontend_id)
          end
          Lich::Util.deep_freeze(@built_in_registry)
          Lich::Util.deep_freeze(@built_in_aliases)
          @user_frontend_ids = []
          nil
        end
      end

      # Returns the stable catalog identifier for a frontend or alias.
      # Unknown values are normalized but are not registered.
      #
      # @param frontend_name [String, Symbol]
      # @return [String]
      def self.canonical_name(frontend_name)
        registry_synchronize do
          key = frontend_name.to_s.downcase
          @aliases.fetch(key, key)
        end
      end

      # Checks if a frontend has a specific capability.
      # @param frontend_name [String] The name of the frontend to check
      # @param capability [Symbol] The capability to check for
      # @return [Boolean]
      def self.has_capability?(frontend_name, capability)
        return false if frontend_name.nil?

        registry_synchronize do
          entry = @registry[canonical_name(frontend_name)]
          entry ? entry[:capabilities].include?(capability.to_sym) : false
        end
      end

      # Retrieves a metadata value for a given frontend.
      # @param frontend_name [String] The name of the frontend
      # @param key [Symbol] The metadata key to retrieve
      # @return [Object, nil]
      def self.metadata_for(frontend_name, key)
        return nil if frontend_name.nil?

        definition_for(frontend_name).dig(:metadata, key)
      rescue ArgumentError
        nil
      end

      # Returns an immutable catalog definition for a registered frontend.
      #
      # Accepted inputs are a non-empty String or Symbol naming an existing
      # registry entry. Invalid or unknown identifiers raise ArgumentError.
      # This method performs no discovery and persists nothing.
      #
      # @param frontend_name [String, Symbol]
      # @return [Hash]
      # @raise [ArgumentError] if frontend_name is blank or unregistered
      def self.definition_for(frontend_name)
        registry_synchronize do
          key = canonical_name(frontend_name)
          raise ArgumentError, 'frontend name must not be empty' if key.empty?
          raise ArgumentError, "unknown frontend: #{frontend_name}" unless @registry.key?(key)

          @definitions[key] ||= Lich::Util.deep_freeze(
            {
              id: key,
              capabilities: @registry.fetch(key)[:capabilities].to_a,
              metadata: deep_copy(@registry.fetch(key)[:metadata])
            }
          )
        end
      end

      # Returns immutable catalog definitions, optionally restricted to those
      # intended for the graphical launcher.
      #
      # @param gui_selectable [Boolean, nil]
      # @return [Array<Hash>]
      def self.definitions(gui_selectable: nil)
        registry_synchronize do
          definitions = @registry.keys.map { |name| definition_for(name) }
          next definitions if gui_selectable.nil?

          definitions.select do |definition|
            definition.dig(:metadata, :gui_selectable) == gui_selectable
          end
        end
      end

      # Returns the canonical platform key used by frontend discovery and
      # launch-plan metadata.
      #
      # @return [Symbol] :darwin, :windows, :linux, or :unsupported
      def self.platform_key
        return :darwin if OS.mac?
        return :linux if OS.linux?
        return :windows if OS.windows?

        :unsupported
      end

      # Validates a canonical platform key used by discovery and launch plans.
      #
      # @param key [Symbol]
      # @return [Symbol]
      # @raise [ArgumentError] when key is not canonical
      def self.validate_platform_key!(key)
        return key if PLATFORM_KEYS.include?(key)

        raise ArgumentError, "invalid platform key: #{key.inspect}"
      end

      # Returns whether the current host is classified as Windows.
      #
      # @return [Boolean]
      def self.windows_platform?
        platform_key == :windows
      end

      # Returns the catalog display name, with a stable fallback for legacy
      # saved entries that predate the catalog.
      #
      # @param frontend_name [String, Symbol]
      # @return [String]
      def self.display_name(frontend_name)
        definition_for(frontend_name).dig(:metadata, :display_name) || frontend_name.to_s.capitalize
      rescue ArgumentError
        frontend_name.to_s.capitalize
      end

      # Returns every recognized frontend name: canonical catalog identifiers
      # followed by their accepted aliases.
      # @return [Array<String>]
      def self.registered_frontends
        registry_synchronize { @registry.keys + @aliases.keys }
      end

      # Returns all frontends that have a specific capability.
      # @param capability [Symbol] The capability to filter by
      # @return [Array<String>]
      def self.frontends_with_capability(capability)
        registry_synchronize do
          canonical = @registry.select { |_name, data| data[:capabilities].include?(capability.to_sym) }.keys
          aliases = @aliases.filter_map do |alias_name, name|
            alias_name if canonical.include?(name)
          end
          canonical + aliases
        end
      end

      # --- Default Frontend Registrations ------------------------

      # Loads the trusted, shipped frontend catalog. Each file is a Ruby Hash in
      # the same vocabulary consumed by #register; mutable user settings remain
      # in FrontendSettings rather than becoming executable Ruby.
      #
      # The manifest is explicit because registry order is user-visible in the
      # GTK selector and retained by the legacy capability constants below.
      # @return [void]
      # @api private
      def self.load_built_in_catalog!
        definitions = BUILT_IN_DEFINITION_FILES.map do |expected_id, file_name|
          path = File.join(__dir__, 'frontend', "#{file_name}.rb")
          definition = module_eval(File.read(path, encoding: 'UTF-8'), path, 1)
          validate_built_in_definition!(definition, expected_id, path)
          {
            id: definition.fetch(:id),
            capabilities: definition.fetch(:capabilities, []).map(&:to_sym),
            metadata: deep_copy(definition.fetch(:metadata, {}))
          }
        end

        validate_built_in_aliases!(definitions)
        definitions.each do |definition|
          register(
            definition.fetch(:id),
            capabilities: definition.fetch(:capabilities, []),
            metadata: definition.fetch(:metadata, {})
          )
        end
        nil
      end
      private_class_method :load_built_in_catalog!

      # Validates the small authoring contract for a shipped definition before
      # any entry is registered, preventing a malformed file from exposing a
      # partial built-in catalog.
      # @api private
      def self.validate_built_in_definition!(definition, expected_id, path)
        raise TypeError, "frontend definition must return a Hash: #{path}" unless definition.is_a?(Hash)

        unknown_keys = definition.keys - %i[id capabilities metadata]
        raise ArgumentError, "unknown frontend definition keys in #{path}: #{unknown_keys.join(', ')}" unless unknown_keys.empty?

        actual_id = definition[:id].to_s.downcase
        raise ArgumentError, "frontend definition id must be #{expected_id}: #{path}" unless actual_id == expected_id
        capabilities = definition.fetch(:capabilities, [])
        raise TypeError, "frontend capabilities must be an Array: #{path}" unless capabilities.is_a?(Array)

        invalid_capabilities = capabilities.reject { |capability| capability.respond_to?(:to_sym) }
        unless invalid_capabilities.empty?
          raise TypeError, "frontend capabilities must be symbols or strings: #{path}"
        end

        unknown_capabilities = capabilities.map(&:to_sym) - CAPABILITY_VOCABULARY
        unless unknown_capabilities.empty?
          raise ArgumentError, "unknown frontend capabilities in #{path}: #{unknown_capabilities.join(', ')}"
        end

        raise TypeError, "frontend metadata must be a Hash: #{path}" unless definition.fetch(:metadata, {}).is_a?(Hash)

        definition
      end
      private_class_method :validate_built_in_definition!

      # Rejects ambiguous aliases before registration can overwrite one based on
      # file order. Canonical built-in identifiers are reserved as aliases too.
      # @api private
      def self.validate_built_in_aliases!(definitions)
        owners = BUILT_IN_FRONTEND_IDS.to_h { |frontend_id| [frontend_id, frontend_id] }
        definitions.each do |definition|
          frontend_id = definition.fetch(:id).to_s.downcase
          Array(definition.dig(:metadata, :aliases)).each do |alias_name|
            alias_id = alias_name.to_s.downcase
            raise ArgumentError, "frontend alias must not be empty: #{frontend_id}" if alias_id.empty?
            if owners.key?(alias_id)
              raise ArgumentError, "duplicate frontend identifier or alias: #{alias_id}"
            end

            owners[alias_id] = frontend_id
          end
        end
        nil
      end
      private_class_method :validate_built_in_aliases!

      load_built_in_catalog!

      seal_built_in_catalog!

      SAGA_LICH_LAUNCH_ENVIRONMENT = definition_for(:saga)
                                     .dig(:metadata, :launch_plans, :linux, :environment)

      # --- Client String -----------------------------------------
      # Default client string (Saga identity) sent during handshake
      CLIENT_STRING = "/FE:WRAYTH /VERSION:1.0.1.28 /P:SAGA /XML"

      # --- Backward-Compatible Constants -------------------------
      # These frozen arrays preserve the built-in capability membership exposed
      # by older Lich versions. They intentionally remain stable when user-defined
      # frontends are loaded. Runtime callers that need current custom frontend
      # membership must use frontends_with_capability or supports_*? instead.
      XML_FRONTENDS      = frontends_with_capability(:xml).freeze
      GSL_FRONTENDS      = frontends_with_capability(:gsl).freeze
      STREAM_FRONTENDS   = frontends_with_capability(:streams).freeze
      MONO_FRONTENDS     = frontends_with_capability(:mono).freeze
      SENTINEL_FRONTENDS = frontends_with_capability(:sentinel).freeze

      # --- Predicate Methods -------------------------------------
      # These now delegate to has_capability? for consistency.

      def self.supports_xml?(fe = $frontend)
        has_capability?(fe, :xml)
      end

      def self.supports_gsl?(fe = $frontend)
        has_capability?(fe, :gsl)
      end

      def self.supports_streams?(fe = $frontend)
        has_capability?(fe, :streams)
      end

      def self.supports_mono?(fe = $frontend)
        has_capability?(fe, :mono)
      end

      def self.supports_room_window?(fe = $frontend)
        has_capability?(fe, :room_window)
      end

      # Whether the front end renders the Saga-identity stream's inline <room>
      # block itself. Others get it rewritten to the legacy roomName/roomDesc
      # layout (see Lich::Common::RoomBlock).
      # Reads the front end's table only; each client's set comes from ClientCapabilities.
      def self.supports_room_element?(fe = $frontend)
        has_capability?(fe, :room_element)
      end

      # Whether the front end handles DragonRealms' <a exist> object links.
      # Others get them stripped to the legacy text (Markup.strip_game_links).
      # Reads the front end's table only; each client's set comes from ClientCapabilities.
      def self.supports_game_links?(fe = $frontend)
        has_capability?(fe, :game_links)
      end

      # Whether the front end handles DragonRealms' creature bold: the doubled
      # <pushBold/><pushBold/> around linked creatures in room-object listings
      # and the single pair around them in action and assess lines. Others get
      # the legacy line: one pair in the listings (Markup.collapse_double_bold)
      # and none elsewhere (Markup.strip_link_bold).
      # Reads the front end's table only; each client's set comes from ClientCapabilities.
      def self.supports_double_bold?(fe = $frontend)
        has_capability?(fe, :double_bold)
      end

      # The running session also gets the sentinel when --sentinel asked for
      # it, so a client can identify as another frontend (stormfront, for the
      # scripts that test for it) and still receive the origin marker.
      def self.supports_sentinel?(fe = $frontend)
        return true if sentinel_requested? && canonical_name(fe) == canonical_name($frontend)

        has_capability?(fe, :sentinel)
      end

      # Whether --sentinel was passed for this session.
      # @return [Boolean]
      def self.sentinel_requested?
        @sentinel_requested == true
      end

      # @param value [Boolean]
      def self.sentinel_requested=(value)
        @sentinel_requested = value == true
      end

      # Build the <playerID> re-emit tag for a detachable client (e.g. Saga).
      #
      # Lich consumes the game's one-time <playerID> during its own login
      # handshake, before a detachable client attaches, so the client never
      # sees it. XMLData.player_id stores the id verbatim, so re-emitting
      # reproduces exactly what a Direct login delivers.
      #
      # Returns the tag string only when player_id is a bare numeric id (the
      # form the game sends). Returns nil otherwise, so callers skip emitting
      # an empty or malformed tag before login has populated the id.
      def self.player_id_tag(player_id)
        id = player_id.to_s
        return nil unless id =~ /\A\d+\z/

        "<playerID id='#{id}'/>"
      end

      # Accessor for the current frontend identity ($frontend global)
      def self.client
        $frontend
      end

      # Setter for the current frontend identity
      def self.client=(value)
        $frontend = value
      end

      # Handshake client string for a frontend: its registry :client_string,
      # else CLIENT_STRING, with the /VERSION: value replaced by version
      # (--fe-version) when one is given.
      def self.client_string(version = nil, frontend: client)
        base = metadata_for(frontend, :client_string) || CLIENT_STRING
        return base if version.nil?

        base.sub(%r{/VERSION:\S+}) { "/VERSION:#{version}" }
      end

      # A front end's own handshake line, as it reaches Lich's proxy: an
      # optional <c> prefix (Frostbite), an optional leading slash (Genie sends
      # "FE:WRAYTH ..."), FE:<name>, and a /XML token. The line ending is kept.
      PROXY_HANDSHAKE_LINE = %r{\A(?<prefix>(?:<c>)?)/?FE:\S+[^\r\n]*?[ \t]/XML(?=[ \t\r\n]|\z)[^\r\n]*(?<eol>\r?\n)?\z}i

      # The handshake to forward for the line a proxied front end sent (the line
      # after the login key). A front end's own handshake is replaced with
      # client_string(version, frontend:), Saga's own /P:SAGA line included
      # (DragonRealms needs Lich's /VERSION:), so every proxied session asks the game
      # for the stream Lich sends Wizard, Frostbite and --without-frontend, and
      # Lich's adapters (RoomBlock, Markup) reshape it for the front end. $frontend
      # is not touched: it comes from the launch arguments, so capability
      # lookups still answer for the real front end.
      #
      # Forwarded unchanged:
      # - a line that is not an /XML handshake (a key, a command, a plain-text client);
      # - any handshake when keep is true (--keep-fe-string or Lich.keep_fe_string).
      #
      # Logs the line received and the line forwarded, with the reason
      # (log_client_string).
      #
      # @param line [String, nil] the line as read from the front end
      # @param version [String, nil] the --fe-version value
      # @param keep [Boolean] forward the front end's own handshake
      # @param frontend [String, nil] the front end, for its registry :client_string
      # @return [String, nil] the line to forward
      def self.proxy_handshake(line, version: nil, keep: false, frontend: client)
        log_client_string(:frontend, line)
        forwarded, note = proxy_handshake_decision(line, version, keep, frontend)
        log_client_string(:game, forwarded, note: note)
        forwarded
      end

      # The line proxy_handshake forwards, and why, for its log line.
      # @return [Array(String, String)] the line to forward and the reason
      def self.proxy_handshake_decision(line, version, keep, frontend)
        match = PROXY_HANDSHAKE_LINE.match(line.to_s)
        return [line, 'forwarded unchanged: not a client string'] unless match
        return [line, "the front end's own: --keep-fe-string or Lich.keep_fe_string"] if keep

        ["#{match[:prefix]}#{client_string(version, frontend: frontend)}#{match[:eol]}", CLIENT_STRING_REPLACED_NOTE]
      end
      private_class_method :proxy_handshake_decision

      # --- Client String Logging ---------------------------------
      # Longest client string log_client_string echoes; the rest is elided.
      CLIENT_STRING_LOG_LIMIT = 160

      # The shape of a front end's handshake line (optional <c>, optional
      # slash, FE:), the only kind of line log_client_string echoes.
      LOGGABLE_CLIENT_STRING = %r{\A(?:<c>)?/?FE:}i

      CLIENT_STRING_LOG_LABELS = { frontend: 'from front end', game: 'sent to game' }.freeze

      # log_client_string's note when Lich sent its client string in place of
      # the front end's (proxy_handshake, send_handshake).
      CLIENT_STRING_REPLACED_NOTE = "Lich's, in place of the front end's"

      # Log one side of the login handshake: the client string the front end
      # sent Lich (:frontend) or the one Lich sent the game (:game).
      #
      # Every login path logs through here, and only the version/handshake line
      # is ever passed in, never the login key that precedes it. A line that is
      # not shaped like a handshake is still withheld (only its length is
      # logged): proxy_handshake forwards whatever a front end sent in that
      # slot, and that could be a key.
      #
      # @param source [Symbol] :frontend or :game
      # @param line [String, nil] the line as read or sent
      # @param note [String, nil] why this string, appended in parentheses
      # @return [void]
      def self.log_client_string(source, line, note: nil)
        message = "info: client string #{CLIENT_STRING_LOG_LABELS.fetch(source)}: #{loggable_client_string(line)}"
        message += " (#{note})" if note
        Lich.log message
      end

      # A client string as log_client_string writes it: the first line only,
      # without its line ending, control characters and invalid UTF-8 shown
      # as ?, capped at CLIENT_STRING_LOG_LIMIT characters; "(none)" for nil,
      # and only the length of a line that is not shaped like a handshake.
      # @param line [String, nil]
      # @return [String]
      def self.loggable_client_string(line)
        return '(none)' if line.nil?

        # Sockets read BINARY, where scrub is a no-op; read the bytes as UTF-8.
        text = line.to_s.dup.force_encoding(Encoding::UTF_8).scrub('?')
        first = text[/\A[^\r\n]*/]
        after = text[first.length..].delete("\r\n").length
        return "(withheld: not a client string, #{first.length + after} characters)" unless first.match?(LOGGABLE_CLIENT_STRING)

        first = first.gsub(/[[:cntrl:]]/, '?')
        if first.length > CLIENT_STRING_LOG_LIMIT
          first = "#{first[0, CLIENT_STRING_LOG_LIMIT]}... (#{first.length - CLIENT_STRING_LOG_LIMIT} more characters)"
        end
        first += " (#{after} characters after a line break withheld)" if after.positive?
        first
      end
      private_class_method :loggable_client_string

      # Send version string, ready signals, and setup commands to the game server.
      # Used during login handshake for wizard/avalon/frostbite frontends, whose
      # own version line is discarded. Logs the version string as sent in place
      # of the front end's (log_client_string).
      def self.send_handshake(version_string)
        log_client_string(:game, version_string, note: CLIENT_STRING_REPLACED_NOTE)
        $_CLIENTBUFFER_.push(version_string.dup)
        Game._puts(version_string)
        2.times do
          sleep 0.3
          $_CLIENTBUFFER_.push("#{$cmd_prefix}\r\n")
          Game._puts($cmd_prefix)
        end
        ["#{$cmd_prefix}_injury 2",
         "#{$cmd_prefix}_flag Display Inventory Boxes 1",
         "#{$cmd_prefix}_flag Display Dialog Boxes 0"].each do |cmd|
          $_CLIENTBUFFER_.push(cmd)
          Game._puts(cmd)
        end
      end

      # @!group Session descriptors
      #
      # A session descriptor is a small JSON file, +<Name>.session+ in
      # +Dir.tmpdir/simutronics/sessions+, that tells other programs (frontends
      # and players' own tools) where they can attach to a running Lich. Two
      # listeners write one: the detachable listener, for the whole session,
      # and the primary frontend listener, only while Lich waits for the
      # frontend it launched to connect, so a frontend that cannot take the
      # port on its command line (Mudlet) can find it. The primary listener's
      # file is removed as soon as that wait ends.
      #
      # Fields (readers must ignore keys they do not know; fields are only ever
      # added, never renamed):
      # * +name+, +host+, +port+ -- the character and the listener.
      # * +pid+ -- the Lich process that wrote the file. Missing in files from
      #   a Lich older than this field.
      # * +hostname+ -- the machine the writer runs on (Socket.gethostname,
      #   read once per process, as UTF-8 with invalid bytes replaced by
      #   U+FFFD), which is where +pid+ means something: a temp directory can
      #   be shared with a container or another host whose pids are different.
      #   Written together with +pid+; null when the OS would not say.
      # * +writer_token+ -- a random value the writing process generates once
      #   and keeps, so that it can recognise its own file at cleanup even
      #   when +hostname+ is null or has changed. It means nothing to readers.
      #   Missing in files from a Lich older than this field.
      # * +game_code+ -- the game instance, as a login code (GS3, GST, GSF, DR,
      #   DRX, DRT, DRF; see Account.login_game_code), or null while it is not
      #   known. Missing in files from a Lich older than this field.
      #
      # Reader rule: a file describes a running session only while its +pid+
      # is alive on the machine named by +hostname+. A Lich that exits without
      # cleanup (the shutdown watchdog's forced exit, SIGKILL, a crash, a
      # reboot that keeps the temp directory) leaves its file behind, and its
      # port can later belong to another program. A reader that wants more certainty can also check that the
      # port accepts a connection. Lich removes files it can prove stale (see
      # {prune_stale_session_files}) each time it writes its own.
      #
      # Files are UTF-8 JSON, written and read as bytes whatever the locale's
      # encodings are. They are written to a hidden temporary name in the same
      # directory and renamed into place, so a reader never sees a half-written
      # file.
      # Removal by another process is best effort: Lich reads a file, decides
      # it may delete it, then deletes it, with no lock between processes, so
      # a second Lich rewriting the same name in that moment can lose its file.

      # Largest descriptor file Lich will read. Real descriptors are well under
      # 1 KiB; anything bigger is not one, and is left alone unread.
      SESSION_DESCRIPTOR_MAX_BYTES = 64 * 1024

      # File name suffix shared by every session descriptor.
      SESSION_DESCRIPTOR_SUFFIX = '.session'

      # Writes this process's session descriptor for +name+, replacing any
      # earlier one this process wrote under another name, after removing
      # descriptors left behind by Lich processes that are no longer running.
      #
      # @param name [String, nil] character name; nothing is written when nil
      # @param host [String] address of the listener
      # @param port [Integer] port of the listener
      # @param display_session [Boolean] log the path and contents when true.
      #   The logged contents escape non-ASCII characters (+\uXXXX+), so a
      #   debug log opened in a locale encoding that cannot hold the host name
      #   still takes the line; the file itself holds the UTF-8 characters.
      # @return [String, nil] the descriptor path, or nil when +name+ is nil
      def self.create_session_file(name, host, port, display_session: true)
        return if name.nil?

        path = File.join(@tmp_session_dir, "#{name.downcase.capitalize}#{SESSION_DESCRIPTOR_SUFFIX}")
        fields = { name: name, host: host, port: port, pid: Process.pid, hostname: session_hostname,
                   writer_token: session_writer_token, game_code: session_game_code }
        session_descriptor = JSON.generate(fields)
        @session_file_mutex.synchronize do
          FileUtils.mkdir_p @tmp_session_dir
          prune_stale_session_files
          remove_own_session_file(@session_file) if @session_file && @session_file != path
          @session_file = path
          Lich.log "writing session descriptor to %s\n%s" % [path, JSON.generate(fields, ascii_only: true)] if display_session
          write_session_file(path, session_descriptor)
        end
        path
      end

      # @return [String, nil] path of the descriptor this process last wrote
      def self.session_file_location
        @session_file
      end

      # Removes the descriptor this process wrote, unless another Lich has
      # since rewritten that file (the same character name running in a second
      # Lich), whose session is still live; best effort across processes (see
      # above). Safe to call more than once and from any thread.
      #
      # @return [Boolean] true when a file was removed
      def self.cleanup_session_file
        @session_file_mutex.synchronize do
          return false if @session_file.nil?

          remove_own_session_file(@session_file)
        end
      end

      # Removes descriptors in the session directory that belong to a Lich
      # that is no longer running: the file is a regular file owned by the
      # current user, written on this machine (+hostname+), and names a +pid+
      # that is not this process and that the OS reports as gone. Everything
      # else is left alone -- files without a +pid+ (an older Lich, which
      # cannot be checked), files from another machine or container,
      # unreadable or oversized files and invalid JSON, symlinks, and other
      # users' files. The owner check applies on POSIX only: Ruby on Windows
      # reports every file as owned, where %TEMP% is per user anyway.
      #
      # A pid the OS has since reused for another process keeps a stale file
      # until that process exits too. Two pid namespaces that share both a
      # temp directory and a host name (a container started with the host's
      # UTS namespace but its own pid namespace) are not told apart.
      #
      # @return [Array<String>] paths of the files removed
      def self.prune_stale_session_files
        Dir.children(@tmp_session_dir).filter_map do |entry|
          next unless entry.end_with?(SESSION_DESCRIPTOR_SUFFIX)

          path = File.join(@tmp_session_dir, entry)
          pid = stale_session_file_pid(path)
          next if pid.nil?

          File.delete(path)
          Lich.log "info: removed stale session descriptor #{path} (pid #{pid} is no longer running)"
          path
        rescue SystemCallError
          nil
        end
      rescue SystemCallError
        []
      end

      # @param path [String] a descriptor file
      # @return [Integer, nil] the dead pid that makes +path+ stale, or nil when
      #   the file must be kept
      def self.stale_session_file_pid(path)
        stat = File.lstat(path)
        return nil unless stat.file? && stat.owned?

        descriptor = read_session_descriptor(path)
        return nil unless descriptor && this_host?(descriptor)

        pid = descriptor['pid']
        return nil unless pid.is_a?(Integer) && pid.positive? && pid != Process.pid

        session_process_alive?(pid) ? nil : pid
      rescue SystemCallError
        nil
      end
      private_class_method :stale_session_file_pid

      # Whether +pid+ may still be running. Only an explicit "no such process"
      # counts as gone: a process owned by another user (EPERM) and any other
      # error count as running, so the sweep never deletes on doubt. This is
      # stricter on purpose than ActiveSessions::Registry.process_alive?, which
      # treats unknown errors as dead. On Windows, Ruby answers "no such
      # process" only when no process has that pid; an exited process that
      # another program still holds a handle to reads as running, which again
      # only keeps a file.
      #
      # @param pid [Integer]
      # @return [Boolean]
      def self.session_process_alive?(pid)
        Process.kill(0, pid)
        true
      rescue Errno::ESRCH
        false
      rescue StandardError
        true
      end
      private_class_method :session_process_alive?

      # This machine's host name, read once per process so that a process
      # still recognises its own descriptor after the name changes (macOS and
      # some Linux setups rename the host when the network changes). The OS
      # returns bytes (a binary String), which JSON refuses to encode when one
      # is not ASCII, so the name is taken as UTF-8 and any invalid byte is
      # replaced: the same machine always produces the same string. A failed
      # read is not remembered, so the next call asks again.
      #
      # @return [String, nil] the host name, or nil when the OS will not say
      def self.session_hostname
        @session_hostname ||= Socket.gethostname.dup.force_encoding(Encoding::UTF_8).scrub.freeze
      rescue StandardError
        nil
      end
      private_class_method :session_hostname

      # The random value that marks this process's descriptors as its own (the
      # +writer_token+ field). Generated once per process.
      #
      # @return [String] 32 hex characters
      def self.session_writer_token
        @session_writer_token ||= SecureRandom.hex(16).freeze
      end
      private_class_method :session_writer_token

      # Whether +descriptor+ was written on this machine, so that its +pid+
      # can be checked here. False when either host name is unknown.
      #
      # @param descriptor [Hash]
      # @return [Boolean]
      def self.this_host?(descriptor)
        hostname = session_hostname
        !hostname.nil? && descriptor['hostname'] == hostname
      end
      private_class_method :this_host?

      # Writes +content+ to +path+ through a hidden temporary file in the same
      # directory and a rename, so readers see the old file or the new one,
      # never a truncated one. Thread#kill and other asynchronous interrupts
      # are held off until the write is complete, so a killed name poller
      # cannot leave a partial file. Where the rename is refused (Windows,
      # while a reader holds the old file open), the file is written in place.
      #
      # @param path [String]
      # @param content [String]
      # @return [void]
      # @raise [SystemCallError] when neither way can write the file
      def self.write_session_file(path, content)
        temporary = File.join(File.dirname(path), ".#{File.basename(path)}.#{Process.pid}.tmp")
        Thread.handle_interrupt(Object => :never) do
          File.binwrite(temporary, content)
          File.rename(temporary, path)
        rescue Errno::EACCES, Errno::EPERM, Errno::EEXIST
          File.binwrite(path, content)
        ensure
          FileUtils.rm_f(temporary)
        end
      end
      private_class_method :write_session_file

      # The game instance for the descriptor's +game_code+ field.
      #
      # @return [String, nil] Account.login_game_code, or nil when Account is
      #   not loaded or cannot answer (a descriptor without the code beats
      #   no descriptor)
      def self.session_game_code
        return nil unless defined?(Lich::Common::Account) && Lich::Common::Account.respond_to?(:login_game_code)

        Lich::Common::Account.login_game_code
      rescue StandardError
        nil
      end
      private_class_method :session_game_code

      # Parses a descriptor file.
      #
      # @param path [String]
      # @return [Hash, nil] the parsed object, or nil when the file is missing,
      #   unreadable, larger than {SESSION_DESCRIPTOR_MAX_BYTES} or not a JSON object
      def self.read_session_descriptor(path)
        return nil if File.size(path) > SESSION_DESCRIPTOR_MAX_BYTES

        parsed = JSON.parse(File.binread(path).force_encoding(Encoding::UTF_8))
        parsed.is_a?(Hash) ? parsed : nil
      rescue SystemCallError, IOError, JSON::ParserError, EncodingError
        nil
      end
      private_class_method :read_session_descriptor

      # Deletes +path+ when it still holds a descriptor this process wrote:
      # this pid and this process's {session_writer_token}. The host name is
      # not compared: it may be null on disk, and the token already tells this
      # process's file apart from any other's.
      #
      # @param path [String]
      # @return [Boolean] true when the file was removed
      def self.remove_own_session_file(path)
        descriptor = read_session_descriptor(path)
        return false unless descriptor && descriptor['pid'] == Process.pid &&
                            descriptor['writer_token'] == session_writer_token

        File.delete(path)
        true
      rescue SystemCallError
        false
      end
      private_class_method :remove_own_session_file

      # @!endgroup

      # Frontend PID tracking functionality

      # Get the current frontend PID
      # @return [Integer, nil] The PID if set, nil otherwise
      def self.pid
        @pid_mutex.synchronize { @frontend_pid }
      end

      # Set the frontend PID
      # @param value [Integer] The PID to store
      # @return [Integer] The stored PID
      def self.pid=(value)
        value = value.to_i
        @pid_mutex.synchronize { @frontend_pid = value }
      end

      # The PID of the frontend Lich launched itself, or nil when it launched
      # none. Frontend.pid goes back to this when no detachable client that
      # declared a PID is attached any more.
      # @return [Integer, nil]
      def self.launched_pid
        @pid_mutex.synchronize { @launched_pid }
      end

      # Records the launched frontend's PID and makes it the current one.
      # @param value [Integer] The PID of the launched frontend process
      # @return [Integer] The stored PID
      def self.launched_pid=(value)
        value = value.to_i
        @pid_mutex.synchronize { @launched_pid = @frontend_pid = value }
      end

      # Initialize PID from parent process (for Warlock)
      # @return [Integer, nil] The resolved frontend PID
      def self.init_from_parent(parent_pid)
        Lich.log "=== Frontend.init_from_parent called ==="
        Lich.log "Parent process PID: #{parent_pid}"

        # Let's see what process this actually is on Windows
        if windows_platform?
          begin
            require 'win32ole'
            wmi = WIN32OLE.connect('winmgmts://')
            rows = wmi.ExecQuery("SELECT Name, ProcessId FROM Win32_Process WHERE ProcessId=#{parent_pid}")
            row = rows.each.first rescue nil
            if row
              Lich.log "Parent process name: #{row.Name}"
            end
          rescue StandardError, LoadError => e
            Lich.log "Could not get parent process name: #{e.message}"
          end
        end

        resolved_pid = resolve_pid(parent_pid)
        Lich.log "resolve_pid(#{parent_pid}) returned: #{resolved_pid}"

        self.pid = resolved_pid
        Lich.log "Frontend PID set to: #{self.pid}"

        resolved_pid
      end

      # Set PID from a detachable frontend such as Profanity or Saga.
      # @param pid [Integer] The PID sent by the client
      # @return [Integer] The stored PID
      def self.set_from_client(pid)
        self.pid = pid
        Lich.log "Frontend PID set from client: #{pid}" if defined?(Lich.log)
        pid
      end

      # Detect and store the frontend process ID
      # Uses various methods depending on how Lich was launched
      # @return [Integer, nil] The detected PID or nil if detection fails
      def self.detect_pid
        # Return existing PID if already set
        current_pid = self.pid
        return current_pid if current_pid && current_pid > 0

        # Try to detect based on launch method
        # This is a fallback for cases where init wasn't called
        parent_pid = Process.ppid
        resolved_pid = resolve_pid(parent_pid)

        if resolved_pid && resolved_pid > 0
          self.pid = resolved_pid
          Lich.log "Frontend PID detected (fallback): #{resolved_pid}" if defined?(Lich.log)
          resolved_pid
        else
          Lich.log "Failed to detect frontend PID" if defined?(Lich.log)
          nil
        end
      end

      # Refocus the frontend window
      # @return [Boolean] true if successful, false otherwise
      def self.refocus
        pid = self.pid
        return false unless pid && pid > 0

        case detect_platform
        when :windows
          refocus_windows(pid)
        when :macos
          refocus_macos(pid)
        when :linux
          refocus_linux(pid)
        else
          false
        end
      end

      # Create a callback for GTK windows to refocus on click
      # @return [Proc] A proc that can be called to refocus the frontend
      def self.refocus_callback
        proc {
          if defined?(GLib) && GLib.respond_to?(:Idle)
            GLib::Idle.add(50) { self.refocus; false }
          else
            self.refocus
          end
        }
      end

      # Detect the current platform
      # @return [Symbol] :windows, :macos, :linux, or :unsupported
      def self.detect_platform
        key = platform_key
        key == :darwin ? :macos : key
      end

      # Resolve PID by walking up process tree to find window owner
      # @param pid [Integer] Starting process ID
      # @return [Integer] The resolved PID
      def self.resolve_pid(pid)
        pid = pid.to_i
        return pid if pid <= 0 # Return as-is if invalid

        # Use the FrontendPID resolver logic
        case detect_platform
        when :windows
          resolve_windows_pid(pid)
        when :linux
          resolve_linux_pid(pid)
        else
          # macOS/other: PID usually already owns the window
          pid
        end
      end

      # Windows-specific PID resolution
      def self.resolve_windows_pid(pid)
        Lich.log "=== resolve_windows_pid starting with PID: #{pid} ==="

        ensure_windows_modules
        require 'win32ole' rescue (return pid)

        begin
          wmi = WIN32OLE.connect('winmgmts://')
          p = pid

          16.times do
            # Get process name for debugging
            rows = wmi.ExecQuery("SELECT Name FROM Win32_Process WHERE ProcessId=#{p}")
            row = rows.each.first rescue nil
            process_name = row ? row.Name : "unknown"
            Lich.log "  Process name: #{process_name}"

            # Check if this process owns any visible window
            found = false
            cb = Fiddle::Closure::BlockCaller.new(
              Fiddle::TYPE_INT,
              [Fiddle::TYPE_VOIDP, Fiddle::TYPE_LONG]
            ) do |hwnd, _|
              next 1 if ::Win32Enum.IsWindowVisible(hwnd).zero?
              buf = [0].pack('L')
              ::Win32Enum.GetWindowThreadProcessId(hwnd, buf)
              if buf.unpack1('L') == p
                found = true
                Lich.log "  Found visible window for PID #{p}"
                0  # stop enumeration
              else
                1  # continue enumeration
              end
            end
            ::Win32Enum.EnumWindows(cb, 0)

            if found
              Lich.log "  Stopping at PID #{p} (#{process_name}) - has visible window"
              return p
            end

            # Walk up to parent process
            parent = windows_parent_pid(wmi, p)

            break if parent.nil? || parent.zero? || parent == p
            p = parent
          end
        rescue => e
          Lich.log "ERROR in resolve_windows_pid: #{e}"
        end

        Lich.log "Fallback: returning original PID #{pid}"
        pid
      end

      # Get parent process ID on Windows
      def self.windows_parent_pid(wmi, pid)
        rows = wmi.ExecQuery("SELECT ParentProcessId FROM Win32_Process WHERE ProcessId=#{pid}")
        row = rows.each.first rescue nil
        row ? row.ParentProcessId.to_i : 0
      end

      # Linux-specific PID resolution
      def self.resolve_linux_pid(pid)
        return pid unless system('which xdotool > /dev/null 2>&1')

        p = pid
        16.times do
          # Check if this process has a window
          return p if system("xdotool search --pid #{p} >/dev/null 2>&1")

          # Walk up to parent process
          begin
            status = File.read("/proc/#{p}/status")
            parent = status[/PPid:\s+(\d+)/, 1].to_i
          rescue
            parent = 0
          end
          return pid if parent.zero? || parent == p
          p = parent
        end

        pid # fallback
      rescue => e
        Lich.log "Error resolving Linux PID: #{e}" if defined?(Lich.log)
        pid
      end

      # Windows refocus implementation
      def self.refocus_windows(pid)
        ensure_windows_modules

        hwnd_buf = Fiddle::Pointer.malloc(Fiddle::SIZEOF_VOIDP)

        enum_cb = Fiddle::Closure::BlockCaller.new(
          Fiddle::TYPE_INT,
          [Fiddle::TYPE_VOIDP, Fiddle::TYPE_LONG]
        ) do |hwnd, _|
          next 1 if ::WinAPI.IsWindowVisible(hwnd).zero?

          pid_tmp = [0].pack('L')
          ::WinAPI.GetWindowThreadProcessId(hwnd, pid_tmp)
          win_pid = pid_tmp.unpack1('L')

          if win_pid == pid
            hwnd_buf[0, Fiddle::SIZEOF_VOIDP] = [hwnd].pack('L!')
            0  # stop enumeration
          else
            1  # continue enumeration
          end
        end

        ::WinAPI.EnumWindows(enum_cb, 0)
        hwnd = hwnd_buf[0, Fiddle::SIZEOF_VOIDP].unpack1('L!')

        if hwnd != 0
          ::WinAPI.SetForegroundWindow(hwnd)
          true
        else
          Lich.log "Frontend window for PID #{pid} not found" if defined?(Lich.log)
          false
        end
      rescue => e
        Lich.log "Error refocusing Windows: #{e}" if defined?(Lich.log)
        false
      end

      # macOS refocus implementation
      def self.refocus_macos(pid)
        return false unless system('which osascript > /dev/null 2>&1')

        script = %{tell application "System Events" to set frontmost of (first process whose unix id is #{pid}) to true}
        _stdout, stderr, status = Open3.capture3('osascript', '-e', script)

        if status.success?
          true
        else
          Lich.log "Error refocusing macOS: #{stderr}" if defined?(Lich.log)
          false
        end
      rescue => e
        Lich.log "Error refocusing macOS: #{e}" if defined?(Lich.log)
        false
      end

      # Linux refocus implementation
      def self.refocus_linux(pid)
        return false unless system('which xdotool > /dev/null 2>&1')

        _stdout, stderr, status = Open3.capture3('xdotool', 'search', '--pid', pid.to_s, 'windowactivate')

        if status.success?
          true
        else
          Lich.log "Error refocusing Linux: #{stderr}" if defined?(Lich.log)
          false
        end
      rescue => e
        Lich.log "Error refocusing Linux: #{e}" if defined?(Lich.log)
        false
      end

      # Ensure Windows modules are loaded (they're defined at top level)
      def self.ensure_windows_modules
        return false unless native_windows_runtime?

        defined?(::Win32Enum) && defined?(::WinAPI)
      end
    end
  end
end

# Top-level alias so all consumers can use bare `Frontend`
Frontend = Lich::Common::Frontend unless defined?(Frontend)
