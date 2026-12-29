# frozen_string_literal: true

module Lich
  module DragonRealms
    module DRCT
      module_function

      # Direction reversal mapping for path reversal
      # Note: With frozen_string_literal: true, string literals are already frozen
      DIRECTION_REVERSE = {
        'northeast' => 'southwest',
        'southwest' => 'northeast',
        'northwest' => 'southeast',
        'southeast' => 'northwest',
        'north'     => 'south',
        'south'     => 'north',
        'east'      => 'west',
        'west'      => 'east',
        'up'        => 'down',
        'down'      => 'up'
      }.freeze unless defined?(DIRECTION_REVERSE)

      # Patterns indicating successful sale at a merchant
      SELL_SUCCESS_PATTERNS = [
        /hands? you \d+ (?:kronars|lirums|dokoras)/i
      ].freeze unless defined?(SELL_SUCCESS_PATTERNS)

      # Patterns indicating failed sale attempt
      SELL_FAILURE_PATTERNS = [
        /I need to examine the merchandise first/,
        /That's not worth anything/,
        /I only deal in pelts/,
        /There's folk around here that'd slit a throat for this/
      ].freeze unless defined?(SELL_FAILURE_PATTERNS)

      BUY_PRICE_PATTERNS = [
        /prepared to offer it to you for (?<amount>.*) (?:kronar|lirum|dokora)s?/,
        /Let me but ask the humble sum of (?<amount>.*) coins/,
        /it would be just (?<amount>\d*) (?:kronar|lirum|dokora)s?/,
        /for a (?:mere )?(?<amount>\d*) (?:kronar|lirum|dokora)s?/,
        /I can let that go for\.\.\.(?<amount>.*) (?:kronar|lirum|dokora)s?/,
        /cost you (?:just )?(?<amount>.*) (?:kronar|lirum|dokora)s?/,
        /it may be yours for just (?<amount>.*) (?:kronar|lirum|dokora)s?/,
        /I'll give that to you for (?<amount>.*) (?:kronar|lirum|dokora)s?/,
        /I'll let you have it for (?<amount>.*) (?:kronar|lirum|dokora)s?/i,
        /I ask that you give (?<amount>.*) copper (?:kronar|lirum|dokora)s?/,
        /it'll be (?<amount>.*) (?:kronar|lirum|dokora)s?/,
        /the price of (?<amount>.*) coins? is all I ask/,
        /tis only (?<amount>.*) (?:kronar|lirum|dokora)s?/,
        /That will be (?<amount>.*) copper (?:kronar|lirum|dokora)s? please/,
        /That'll be (?<amount>.*) copper (?:kronar|lirum|dokora)s?/,
        /to you for (?<amount>.*) (?:kronar|lirum|dokora)s?/,
        /I ask (?<amount>.*) copper (?:kronar|lirum|dokora)s or if you would prefer/,
        /Cost you just (?<amount>.*) (?:kronar|lirum|dokora)s?, okie dokie\?/i,
        /It will cost just (?<amount>.*) (?:kronar|lirum|dokora)s?/i,
        /I would suggest (?<amount>.*) (?:kronar|lirum|dokora)s?/i,
        /to you for (?<amount>.*) (?:kronar|lirum|dokora)s?/i,
        /asking (?<amount>.*) (?:kronar|lirum|dokora)s?/i
      ].freeze unless defined?(BUY_PRICE_PATTERNS)

      # Patterns indicating buy action without price info
      BUY_NON_PRICE_PATTERNS = [
        'You decide to purchase',
        'Buy what'
      ].freeze unless defined?(BUY_NON_PRICE_PATTERNS)

      # Patterns indicating successful ASK request
      ASK_SUCCESS_PATTERNS = [
        /hands you/
      ].freeze unless defined?(ASK_SUCCESS_PATTERNS)

      # Patterns indicating failed ASK request
      ASK_FAILURE_PATTERNS = [
        /does not seem to know anything about that/,
        /All I know about/,
        /To whom are you speaking/,
        /Usage: ASK/
      ].freeze unless defined?(ASK_FAILURE_PATTERNS)

      # ORDER refusal when the character has no free hand for the item
      ORDER_HANDS_FULL_PATTERN = /^You realize your hands are full, and stop\./ unless defined?(ORDER_HANDS_FULL_PATTERN)

      # Replies to ORDER <n> FROM <npc>, used by {.order_from_npc_result}.
      # The sale and "that much" are the Shard theurgist's (2026-12-04 log);
      # "enough" is the reply theurgy.lic waits for from the monk.
      ORDER_FROM_NPC_SUCCESS_PATTERN = /^You decide to purchase/ unless defined?(ORDER_FROM_NPC_SUCCESS_PATTERN)
      ORDER_FROM_NPC_NO_COINS_PATTERN = /^You realize you don't have (?:that much|enough)/ unless defined?(ORDER_FROM_NPC_NO_COINS_PATTERN)

      # The towns find.lic takes as its first argument, in its own spelling.
      FIND_NPC_TOWNS = %w[crossing dirge shard boar riverhaven].freeze unless defined?(FIND_NPC_TOWNS)

      # Visit a merchant and sell an item.
      # Usually to sell junk at pawn shops.
      #
      # The item is referenced through {DRCI.item_ref}, like the DRCI verbs: a
      # noun gets "my ", while "my sword" and "#<id>" are sent unchanged.
      #
      # Returns false without selling when the item is not in hand or the
      # walk to +room+ fails, so the item is never offered in another room.
      def sell_item(room, item)
        return false unless DRCI.in_hands?(item)
        return false unless walk_to_merchant(room, "selling #{item}")

        case DRC.bput("sell #{DRCI.item_ref(item)}", *SELL_SUCCESS_PATTERNS, *SELL_FAILURE_PATTERNS)
        when *SELL_SUCCESS_PATTERNS
          true
        when *SELL_FAILURE_PATTERNS
          false
        end
      end

      # Visit a merchant and buy an item by offering their asking price.
      # Usually for restocking ammunition or other misc items.
      #
      # Returns nil without buying when the walk to +room+ fails, so nothing
      # is bought from whichever merchant stands in another room.
      def buy_item(room, item)
        return unless walk_to_merchant(room, "buying #{item}")

        all_patterns = BUY_PRICE_PATTERNS + BUY_NON_PRICE_PATTERNS
        result = DRC.bput("buy #{item}", *all_patterns)

        match_data = BUY_PRICE_PATTERNS.lazy.filter_map { |p| p.match(result) }.first
        amount = match_data[:amount] if match_data

        fput("offer #{amount}") if amount
      end

      # Visit a merchant and ask for an item.
      # Usually this is for bundling ropes or gem pouches.
      #
      # Returns false without asking when the walk to +room+ fails.
      def ask_for_item?(room, name, item)
        return false unless walk_to_merchant(room, "asking #{name} for #{item}")

        case DRC.bput("ask #{name} for #{item}", *ASK_SUCCESS_PATTERNS, *ASK_FAILURE_PATTERNS)
        when *ASK_SUCCESS_PATTERNS
          true
        else
          false
        end
      end

      # Visit a merchant and order from a menu.
      #
      # Returns nil without ordering when the walk to +room+ fails: ORDER takes
      # a menu number, so the same ORDER in another shop could buy another item.
      #
      # Also returns nil when the character cannot pay (that reply is matched
      # ignoring case, as bput matches it), or when either ORDER
      # gets "You realize your hands are full, and stop." That refusal is
      # matched so it returns at once instead of waiting out bput's timeout.
      # On success it returns bput's match, 'takes some coins from you'.
      #
      # A timeout on either ORDER returns '' (bput's timeout value), which is
      # truthy. Test the result with +.to_s.empty?+ or compare it with the
      # success text; a plain truthiness check counts a timeout as a purchase.
      def order_item(room, item_number)
        return unless walk_to_merchant(room, "ordering #{item_number}")

        quote = DRC.bput("order #{item_number}", 'Just order it again', 'you don\'t have enough coins', ORDER_HANDS_FULL_PATTERN)
        return if quote.match?(/you don't have enough coins/i) || quote.match?(ORDER_HANDS_FULL_PATTERN)

        result = DRC.bput("order #{item_number}", 'takes some coins from you', ORDER_HANDS_FULL_PATTERN)
        result unless result.match?(ORDER_HANDS_FULL_PATTERN)
      end

      # Visit a merchant and order from a menu, like {.order_item}, and say
      # how it went. ORDER is sent twice: the first gets the merchant's
      # quote ("Just order it again"), the second pays.
      #
      # When both hands already hold something it returns +:hands_full+
      # before walking or ordering: the game refuses the paying ORDER with
      # "You realize your hands are full, and stop." The hands are read from
      # {DRCI.held_ids}, so an empty hand (id nil, name "Empty") counts as
      # free.
      #
      # Differences from {.order_item}, which is unchanged: the up-front hands
      # check, and no paying ORDER after the first ORDER timed out (order_item
      # sends one). Otherwise both ORDERs wait for the same replies, so
      # +:bought+ is exactly when order_item returns
      # 'takes some coins from you'. Like order_item, the paying ORDER does
      # not wait for "you don't have enough coins": that text is matched
      # anywhere in a line, so speech quoting it could hide a sale that went
      # through. Coins that run short between the two ORDERs give +:timeout+
      # after bput's timeout.
      #
      # To get the id of the item bought, run it inside {DRCI.id_into_hand}.
      #
      # @param room [Integer, String] the shop's room id or map tag
      # @param item_number [Integer, String] the menu number to ORDER
      # @return [Symbol]
      #   +:bought+ "takes some coins from you" on the paying ORDER;
      #   +:hands_full+ both hands held something (nothing walked or sent),
      #   or {ORDER_HANDS_FULL_PATTERN} on either ORDER (no paying ORDER after
      #   the first);
      #   +:unreachable+ the walk to +room+ failed (nothing sent);
      #   +:no_coins+ "you don't have enough coins", ignoring case, on the
      #   first ORDER (no paying ORDER);
      #   +:timeout+ no matching reply to either ORDER (no paying ORDER after
      #   the first)
      #
      # @example Leather 3 from the shop in room 8860, and its id
      #   leather_id = DRCI.id_into_hand(name: 'leather') { DRCT.order_item_result(8860, 3) == :bought }
      #   DRCI.put_away_item_result("##{leather_id}", '#758550') if leather_id
      #
      # @example Right hand leather, left hand cloth
      #   DRCT.order_item_result(8860, 8) #=> :hands_full
      #
      # @see .order_item
      def order_item_result(room, item_number)
        if DRCI.held_ids.size >= 2
          Lich::Messaging.msg('bold', "DRCT: Both hands are full, so not ordering #{item_number}.")
          return :hands_full
        end
        return :unreachable unless walk_to_merchant(room, "ordering #{item_number}")

        quote = DRC.bput("order #{item_number}", 'Just order it again', 'you don\'t have enough coins', ORDER_HANDS_FULL_PATTERN)
        return order_reply_result(quote) unless quote.to_s.match?(/just order it again/i)

        order_reply_result(DRC.bput("order #{item_number}", 'takes some coins from you', ORDER_HANDS_FULL_PATTERN))
      end

      # Internal to {.order_item_result}: the Symbol for the text bput
      # matched on an ORDER ('' when nothing matched).
      # @api private
      def order_reply_result(reply)
        case reply.to_s
        when ORDER_HANDS_FULL_PATTERN then :hands_full
        when /you don't have enough coins/i then :no_coins
        when /takes some coins from you/i then :bought
        else :timeout
        end
      end

      # Find an NPC that wanders around town and order from its menu, e.g.
      # the Shard theurgist's primers. The fixed-shop counterpart is
      # {.order_item_result}; this differs in two ways:
      # - the NPC is found with find.lic (the routes are +wandering_npcs+ in
      #   base-town), not walked to by room id;
      # - ORDER names the NPC (+order 103 from theurgist+) and is sent once:
      #   the NPC sells at once, with no quote to confirm.
      #
      # Each call sends at most one ORDER, and each ORDER pays. It goes
      # through bput's +no_resend+ option, so a type-ahead, +...wait+ or stun
      # line (which may answer another script's command) is only read, never
      # answered with a second ORDER. Only the replies below decide the
      # result. Anything else, including silence, is +:timeout+: the ORDER
      # may or may not have bought the item (a late reply, wording these
      # patterns don't know, a refusal, or an NPC that walked off before the
      # ORDER landed). The method never orders again on an unknown outcome,
      # so a caller that wants to retry checks first whether it got the item.
      #
      # Like {.order_item_result} it returns +:hands_full+ without searching
      # when both hands hold something, and matches
      # {ORDER_HANDS_FULL_PATTERN} on the ORDER.
      #
      # @param npc [String] the NPC's noun, as find.lic and ORDER take it
      #   (e.g. 'theurgist'); matched as a whole word against DRRoom.npcs
      # @param item_number [Integer, String] the menu number to ORDER
      # @param town [String, nil] the town to search, e.g. 'Shard' or
      #   'Boar Clan'. Passed to find only when find knows it
      #   ({FIND_NPC_TOWNS}); otherwise, and when nil, find picks the town
      #   itself (the NPC's town for the NPCs it knows, such as theurgist ->
      #   Shard; Crossing for the rest).
      # @return [Symbol]
      #   +:bought+ the sale ({ORDER_FROM_NPC_SUCCESS_PATTERN});
      #   +:no_coins+ {ORDER_FROM_NPC_NO_COINS_PATTERN};
      #   +:hands_full+ both hands held something (nothing searched or sent),
      #   or {ORDER_HANDS_FULL_PATTERN} on the ORDER;
      #   +:not_found+ find did not leave the NPC in the room (no ORDER sent);
      #   +:timeout+ the ORDER was sent and got none of those replies; the
      #   outcome is unknown
      #
      # @example A wolf primer from the Shard theurgist
      #   DRCM.ensure_copper_on_hand(250, settings, 'Shard')
      #   DRCT.order_from_npc_result('theurgist', 103, 'Shard') #=> :bought
      #
      # @see .order_item_result
      def order_from_npc_result(npc, item_number, town = nil)
        if DRCI.held_ids.size >= 2
          Lich::Messaging.msg('bold', "DRCT: Both hands are full, so not ordering #{item_number} from #{npc}.")
          return :hands_full
        end

        DRC.wait_for_script_to_complete('find', find_npc_args(npc, town))
        unless npc_in_room?(npc)
          Lich::Messaging.msg('bold', "DRCT: Could not find #{npc}, so not ordering #{item_number}.")
          return :not_found
        end

        case DRC.bput("order #{item_number} from #{npc}", { 'no_resend' => true }, ORDER_FROM_NPC_SUCCESS_PATTERN, ORDER_FROM_NPC_NO_COINS_PATTERN, ORDER_HANDS_FULL_PATTERN).to_s
        when ORDER_FROM_NPC_SUCCESS_PATTERN then :bought
        when ORDER_FROM_NPC_NO_COINS_PATTERN then :no_coins
        when ORDER_HANDS_FULL_PATTERN then :hands_full
        else
          Lich::Messaging.msg('bold', "DRCT: No known reply from #{npc} to order #{item_number}; not ordering again.")
          :timeout
        end
      end

      # Internal to {.order_from_npc_result}: find.lic's arguments, the town
      # in find's spelling ('Boar Clan' -> 'boar') when find knows it.
      #
      # @param npc [String] the NPC's noun
      # @param town [String, nil] the town to search, or nil
      # @return [Array<String>] [town, npc] when find knows the town, else [npc]
      # @api private
      def find_npc_args(npc, town)
        find_town = town.to_s.split.first.to_s.downcase
        FIND_NPC_TOWNS.include?(find_town) ? [find_town, npc] : [npc]
      end

      # Internal to {.order_from_npc_result}: whether an NPC whose name has
      # +npc+ as a whole word is in the room.
      #
      # @param npc [String] the NPC's noun
      # @return [Boolean] true when DRRoom.npcs lists a matching NPC
      # @api private
      def npc_in_room?(npc)
        DRRoom.npcs.to_a.any? { |room_npc| room_npc =~ /\b#{Regexp.escape(npc)}\b/i }
      end

      # Internal to the merchant helpers above; not meant for scripts.
      # Walks to the merchant's +room+ (a room id or map tag; this can take
      # minutes, like walk_to) and returns walk_to's result. When the walk
      # fails it says which purchase or sale was skipped, because walk_to is
      # silent on some failures, e.g. a nil room or a locked shop door.
      # A map tag with no rooms gets one line here instead of walk_to's own
      # "No go2 targets" line followed by this one.
      # @api private
      def walk_to_merchant(room, action)
        if map_tag?(room) && Map.rooms_by_tag(room).empty?
          Lich::Messaging.msg('bold', "DRCT: No go2 targets matching '#{room}' found, so not #{action}.")
          return false
        end

        return true if walk_to(room)

        where = if room.nil?
                  'the shop (no room given)'
                elsif map_tag?(room)
                  "a room tagged #{room}"
                else
                  "room #{room}"
                end
        Lich::Messaging.msg('bold', "DRCT: Could not reach #{where}, so not #{action}.")
        false
      end

      # Internal: true when walk_to reads +room+ as a map tag (a String with
      # a letter in it) rather than a room id. Shared by walk_to and
      # walk_to_merchant so the failure message names the room the same way
      # walk_to looked it up.
      # @api private
      def map_tag?(room)
        room.is_a?(String) && room.count('a-zA-Z') > 0
      end

      private_class_method :walk_to_merchant, :map_tag?, :order_reply_result

      def dispose(item, trash_room = nil, worn_trashcan = nil, worn_trashcan_verb = nil)
        return unless item

        DRCT.walk_to(trash_room) unless trash_room.nil?
        DRCI.dispose_trash(item, worn_trashcan, worn_trashcan_verb)
      end

      def refill_lockpick_container(lockpick_type, hometown, container, count)
        return if count < 1

        room = get_data('town')[hometown]['locksmithing']['id']

        if room.nil?
          Lich::Messaging.msg('bold', 'DRCT: No locksmith location found for current hometown. Skipping refilling.')
          return
        end

        walk_to(room)
        if Room.current.id != room
          Lich::Messaging.msg('bold', 'DRCT: Could not reach locksmith location. Skipping refilling.')
          return
        end

        count.times do
          buy_item(room, "#{lockpick_type} lockpick")
          unless DRCI.put_away_item_unsafe?('my lockpick', "my #{container}", 'on')
            Lich::Messaging.msg('bold', "DRCT: Failed to put lockpick on #{container}. Check your lockpick settings - mixing types in a container is not allowed.")
            break
          end
        end

        # Be polite to Thieves, who need the room to be empty
        DRC.fix_standing
        move('out') if XMLData.room_exits.include?('out')
      end

      # Maximum number of times walk_to will retry navigation before giving up.
      # Prevents unbounded recursion (and eventual SystemStackError) when the
      # game server connection is lost or go2 repeatedly fails.
      MAX_WALK_TO_RETRIES = 3

      # Seconds walk_to waits for Room.current to resolve a room it could not
      # resolve at first, before treating the room as unresolved. This also
      # bounds how fast a caller that loops on walk_to without checking the
      # result retries from such a room.
      WALK_TO_UNRESOLVED_WAIT = 1

      # Seconds of travel without progress (no room change, no escort, no
      # moving terrain) after which walk_to treats go2 as stuck and replaces
      # it. Only time go2 spends unpaused counts.
      WALK_TO_STALL_SECONDS = 90

      # Most seconds one pass of walk_to's travel loop adds to the stall time.
      # A pass takes about half a second; a longer gap means the calling
      # script itself was paused (for example ;pause all), and that time is
      # not go2 being stuck.
      WALK_TO_MAX_TICK_SECONDS = 5

      # Navigate to +target_room+ using the go2 script.
      #
      # Room.current (the map's resolver, Map.current) is the only rule for
      # where the character is, both for the start room and for arrival, so
      # walk_to is exactly as strict as that resolver and no stricter. From a
      # room it cannot resolve, even after waiting WALK_TO_UNRESOLVED_WAIT
      # seconds, walk_to sends nothing and returns false; this holds for tag
      # targets too (see tag_to_id).
      #
      # @param target_room [Integer, String] room id or map tag (e.g. 'bank')
      # @param restart_on_fail [Boolean] retry navigation on failure
      # @param retry_depth [Integer] internal counter -- callers should not set this
      # @return [Boolean] true if the character is now in the target room
      # @note Does not walk when called from the calling script's own
      #   +before_dying+ or +at_exit+ handlers. go2 starts as a child of the
      #   calling script (see #start_go2), and Lich admits no new children
      #   once that script is being stopped, so go2 never starts there and
      #   walk_to returns false (after MAX_WALK_TO_RETRIES retries, with
      #   +restart_on_fail+).
      # @note A paused go2 is left alone: walk_to does not replace, stop or
      #   restart it, and does not count the paused time toward
      #   WALK_TO_STALL_SECONDS, so walk_to waits for as long as the player
      #   keeps go2 paused.
      # @note A go2 killed from outside walk_to on purpose (the player's
      #   +;kill go2+, or Script.kill('go2')) ends the walk: walk_to returns
      #   false and does not start go2 again, unless the character is already
      #   in +target_room+. go2 ending by itself short of the room, or stopped
      #   by another script's stop_script, is still retried (see
      #   #go2_killed_externally?). While walk_to is between two go2s
      #   (retreating, opening a door) there is no go2 for +;kill go2+ to
      #   find, so a kill typed then is answered "does not appear to be
      #   running" and the walk goes on; +;kill+ the calling script to end it.
      def walk_to(target_room, restart_on_fail = true, retry_depth: 0)
        target_room = tag_to_id(target_room) if map_tag?(target_room)

        return false if target_room.nil?

        room_num = target_room.to_i
        current_id = walk_to_current_room_id
        return true if room_num == current_id
        return walk_to_unresolved_failure(room_num) if current_id.nil?

        DRC.fix_standing

        script_handle = start_go2(room_num, force: true)

        stalled_for = 0.0
        last_tick = walk_to_clock
        prev_room = XMLData.room_description + XMLData.room_title

        # Each walk owns its recovery flags. With fixed keys, a second walk_to
        # in another script replaced these matchers and cleared a pending
        # match, and whichever walk ended first deleted them for both.
        # The keys are made before the begin and added inside it, so the
        # ensure deletes them even if the script is killed between the adds.
        closed_shop = Flags.unique_key('travel-closed-shop')
        engaged = Flags.unique_key('travel-engaged')

        begin
          Flags.add(closed_shop, 'The door is locked up tightly for the night', 'You smash your nose', '^A servant (blocks|stops)')
          Flags.add(engaged, 'You are engaged')
          while go2_active?(script_handle)
            now = walk_to_clock
            elapsed = [now - last_tick, WALK_TO_MAX_TICK_SECONDS].min
            last_tick = now

            if go2_paused?(script_handle)
              # The player paused go2. Leave it alone and drop what it ran
              # into; the game says it again once go2 moves.
              Flags.reset(closed_shop)
              Flags.reset(engaged)
            else
              stalled_for += elapsed
              if Flags[closed_shop]
                Flags.reset(closed_shop)
                stop_go2(script_handle)
                break if go2_killed_externally?(script_handle)
                if /You open/ !~ DRC.bput('open door', 'It is locked', 'You .+', 'What were')
                  restart_on_fail = false
                  break
                end
                stalled_for = 0.0
                script_handle = start_go2(room_num, force: true)
              end
              if Flags[engaged]
                Flags.reset(engaged)
                stop_go2(script_handle)
                break if go2_killed_externally?(script_handle)

                DRC.retreat
                stalled_for = 0.0
                script_handle = start_go2(room_num, force: true)
              end
              if stalled_for > WALK_TO_STALL_SECONDS
                stop_go2(script_handle)
                break if !restart_on_fail || go2_killed_externally?(script_handle)

                stalled_for = 0.0
                script_handle = start_go2(room_num, force: true)
              end
            end
            if Script.running?('escort') || Script.running?('bescort') || (XMLData.room_description + XMLData.room_title) != prev_room || XMLData.room_description =~ /The terrain constantly changes as you travel along on your journey/
              stalled_for = 0.0
            end
            prev_room = XMLData.room_description + XMLData.room_title
            pause 0.5
          end
        ensure
          Flags.delete(closed_shop)
          Flags.delete(engaged)
        end

        current_id = walk_to_current_room_id
        arrived = current_id == room_num
        if !arrived && restart_on_fail
          return walk_to_killed_failure(room_num) if go2_killed_externally?(script_handle)
          return walk_to_unresolved_failure(room_num) if current_id.nil?

          if retry_depth >= MAX_WALK_TO_RETRIES
            Lich::Messaging.msg('bold', "DRCT: Failed to navigate to room #{room_num} after #{MAX_WALK_TO_RETRIES} retries, giving up.")
            return false
          end
          Lich::Messaging.msg('bold', "DRCT: Failed to navigate to room #{room_num}, attempting again (#{retry_depth + 1}/#{MAX_WALK_TO_RETRIES}).")
          return walk_to(room_num, true, retry_depth: retry_depth + 1)
        end
        arrived
      end

      # Starts go2 to +room_num+ as a child of the calling script
      # (Script.start_child), so Lich stops it when that script dies. Started
      # with start_script, go2 was unparented: a caller killed mid-walk (for
      # example hunting-buddy on its way to a hunting room) left go2 walking
      # the character on with nothing in charge. Outside a script it starts go2
      # the old way (Script.start_child falls back to Script.start).
      #
      # @param room_num [Integer] destination room id
      # @param force [Boolean] start even if a go2 is already running
      # @return [Script, nil] the go2 script, or nil when it did not start
      #   (including from the calling script's before_dying/at_exit handlers)
      # @api private
      def start_go2(room_num, force: false)
        Script.start_child('go2', room_num.to_s, force ? { force: true } : {})
      end

      # Whether +script_handle+ (a go2 from #start_go2) is still running.
      # Script.running leaves out hidden scripts, and the child of a hidden
      # caller is hidden, so Script.hidden is checked too.
      #
      # @param script_handle [Script, nil]
      # @return [Boolean]
      # @api private
      def go2_active?(script_handle)
        return false unless script_handle

        Script.running.include?(script_handle) || Script.hidden.include?(script_handle)
      end

      # Whether +script_handle+ (a go2 from #start_go2) is paused, as by
      # ;pause go2 or a bare ;pause.
      #
      # @param script_handle [Script, nil]
      # @return [Boolean]
      # @api private
      def go2_paused?(script_handle)
        script_handle&.paused? == true
      end

      # Whether +script_handle+ (a go2 from #start_go2) was stopped from
      # outside walk_to on purpose: by the player's +;kill go2+ (or a bare
      # +;kill+ while go2 is the newest script), or by Script.kill('go2'),
      # which another script may call and which die_with propagation uses.
      # Each sets the script's +killed_externally+ mark (see
      # ClientCommands.kill_from_client and Script.kill). walk_to does not
      # start go2 again after such a stop (#2657).
      #
      # Unmarked stops read false, so walk_to still retries after them: go2
      # ending by itself short of the room, walk_to's own #stop_go2, and
      # another script's stop_script/kill_script, which calls Script#kill
      # directly. afk relies on that last one: it clears the character's
      # hands or feet and stops go2 so that walk_to starts it again.
      #
      # @param script_handle [Script, nil]
      # @return [Boolean]
      # @api private
      def go2_killed_externally?(script_handle)
        script_handle&.killed_externally == true
      end

      # Stops +script_handle+ (a go2 from #start_go2) and waits until it has
      # left the script registry, so a go2 started next is not refused as a
      # duplicate. Stops that script object itself, never another go2 the
      # player or another script started (kill_script picks by name).
      #
      # @param script_handle [Script, nil]
      # @return [void]
      # @api private
      def stop_go2(script_handle)
        script_handle&.kill
        pause 0.5 while go2_active?(script_handle)
      end

      # Monotonic seconds for walk_to's stall time, unaffected by wall-clock
      # changes.
      #
      # @return [Float]
      # @api private
      def walk_to_clock
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      # The room Room.current resolves, or nil when it still cannot resolve
      # the room after waiting WALK_TO_UNRESOLVED_WAIT seconds. Room.current
      # is nil for an unresolved room, and nil is falsy with or without Lich's
      # NilClass patch, so this reads the same either way.
      def walk_to_current_room
        room = Room.current
        return room if room

        pause WALK_TO_UNRESOLVED_WAIT
        Room.current
      end

      # The id of walk_to_current_room, or nil when it is unresolved.
      def walk_to_current_room_id
        walk_to_current_room&.id
      end

      # Reports that go2 was killed short of +room_num+ (see
      # #go2_killed_externally?) and that walk_to is not starting it again.
      #
      # @param room_num [Integer] the room walk_to was walking to
      # @return [false]
      # @api private
      def walk_to_killed_failure(room_num)
        Lich::Messaging.msg('bold', "DRCT: go2 was killed before reaching room #{room_num}, not trying again.")
        false
      end

      def walk_to_unresolved_failure(room_num)
        walk_to_unresolved_message("cannot walk to room #{room_num}")
        false
      end

      # Logs that the current room is unresolved, followed by +consequence+
      # (what the caller could not do because of it).
      def walk_to_unresolved_message(consequence)
        Lich::Messaging.msg('bold', "DRCT: Unable to resolve the current room, #{consequence}.")
      end

      private_class_method :start_go2, :go2_active?, :go2_paused?, :go2_killed_externally?,
                           :stop_go2, :walk_to_clock
      private_class_method :walk_to_current_room, :walk_to_current_room_id,
                           :walk_to_killed_failure, :walk_to_unresolved_failure,
                           :walk_to_unresolved_message

      # The id of the nearest room tagged +target+, measured from the room
      # Room.current resolves, or nil (with a message) when there is none or
      # the current room is still unresolved after walk_to_current_room's wait.
      def tag_to_id(target)
        target_list = Map.rooms_by_tag(target)

        if target_list.empty?
          Lich::Messaging.msg('bold', "DRCT: No go2 targets matching '#{target}' found.")
          return nil
        end

        start = walk_to_current_room
        if start.nil?
          walk_to_unresolved_message("cannot find the nearest room tagged '#{target}'")
          return nil
        end

        start_room = start.id
        if target_list.include?(start_room)
          Lich::Messaging.msg('plain', "DRCT: You're already here.")
          return start_room
        end
        _previous, shortest_distances = start.dijkstra(target_list)
        if shortest_distances.nil?
          Lich::Messaging.msg('bold', "DRCT: Pathfinding failed while looking for a '#{target}' tag.")
          return nil
        end

        target_list.delete_if { |room_id| shortest_distances[room_id].nil? }
        if target_list.empty?
          Lich::Messaging.msg('bold', "DRCT: Couldn't find a path from here to any room with a '#{target}' tag.")
          return nil
        end

        target_id = target_list.sort { |a, b| shortest_distances[a] <=> shortest_distances[b] }.first
        unless target_id && (destination = Map[target_id])
          Lich::Messaging.msg('bold', "DRCT: Something went wrong! Debug failed with target_id=#{target_id}, destination=#{destination}, tag='#{target}'.")
          return nil
        end
        target_id
      end

      def retreat(ignored_npcs = [])
        return if DRRoom.unignored_npcs(ignored_npcs).empty?

        DRC.retreat(ignored_npcs)
      end

      # find_empty_room gives up after this many searches in a row in which
      # walk_to reached none of the search rooms. Searches that reach a room
      # but find it occupied are not counted: those wait for max_search_attempts.
      MAX_UNREACHABLE_SEARCHES = 3

      def find_empty_room(search_rooms, idle_room, predicate = nil, min_mana = 0, strict_mana = false, max_search_attempts = Float::INFINITY, prioritize_buddies = false)
        find_empty_room_search(search_rooms, idle_room, predicate, min_mana, strict_mana, max_search_attempts, prioritize_buddies, [])
      end

      # The search behind find_empty_room. rejected_by_predicate holds the
      # positions (indexes into search_rooms, so a room id listed twice is
      # judged per visit) the buddy pass's predicate just rejected; the
      # empty-room search skips them until it idles, instead of running the
      # predicate (and its side effects) in those rooms again straight away.
      def find_empty_room_search(search_rooms, idle_room, predicate, min_mana, strict_mana, max_search_attempts, prioritize_buddies, rejected_by_predicate)
        # With an idle room and no max_search_attempts, an empty list would
        # idle forever without searching anything.
        if search_rooms.nil? || search_rooms.empty?
          Lich::Messaging.msg('bold', 'DRCT: No rooms to search, stopping the search.')
          return false
        end

        search_attempt = 0
        unreachable_searches = 0
        buddy_pass_rejected = []
        check_mana = min_mana > 0
        loop do
          search_attempt += 1
          Lich::Messaging.msg('plain', "DRCT: Search attempt #{search_attempt} of #{max_search_attempts} to find a suitable room.")
          found_empty = false
          reached_any = false
          search_rooms.each_with_index do |room_id, index|
            if rejected_by_predicate.include?(index)
              # Reached and judged by the buddy pass a moment ago.
              reached_any = true
              next
            end

            # walk_to returns true when it believes it reached the target and
            # false when it could not confirm arrival (see walk_to); such a room
            # is skipped for this pass rather than waiting for Room.current to
            # change.
            reached = walk_to(room_id)
            reached_any ||= reached

            last_buddy_room = false
            nemesis_with_buddy = false
            predicate_rejected = false
            if prioritize_buddies
              # The buddy pass is the first pass over the rooms, and it never
              # runs past its last room: it returns at a buddy room or, at the
              # last room, through the fallback below. A room is a buddy room
              # if it has a friend and no nemesis, and the caller's predicate
              # (if any) accepts it -- the predicate is only asked in rooms
              # with a friend, so the buddy pass doesn't run the caller's
              # checks (which may search or speak) in other rooms. An
              # unreachable room is skipped.
              buddy_here = reached && (DRRoom.pcs & UserVars.friends).any?
              nemesis_with_buddy = buddy_here && (DRRoom.pcs & UserVars.hunting_nemesis).any?
              suitable_room = buddy_here && !nemesis_with_buddy
              if suitable_room && predicate
                suitable_room = predicate.call(search_attempt)
                predicate_rejected = !suitable_room
                buddy_pass_rejected << index if predicate_rejected
              end
              last_buddy_room = index == search_rooms.size - 1
            else
              # walk_to returned false: skip the room for this pass.
              next unless reached

              suitable_room = predicate ? predicate.call(search_attempt) : (DRRoom.pcs - DRRoom.group_members).empty?
            end
            mana_short = false
            if suitable_room && check_mana && !(DRStats.moon_mage? || DRStats.trader?)
              found_empty = true
              suitable_room = (DRCA.perc_mana >= min_mana)
              mana_short = !suitable_room
            end
            return true if suitable_room
            next unless last_buddy_room

            # The buddy pass ended without a buddy room. Start the empty-room
            # search now instead of idling for another attempt. It checks mana
            # first and relaxes it (without strict_mana) only if no room has
            # enough.
            outcome = if !reached
                        'Could not reach last room in list, and found no buddies.'
                      elsif mana_short
                        'Reached last room in list, and found buddies but not the right mana.'
                      elsif nemesis_with_buddy
                        'Reached last room in list, and found buddies but also a nemesis.'
                      elsif predicate_rejected
                        'Reached last room in list, and found buddies but the room did not suit.'
                      else
                        'Reached last room in list, and found no buddies.'
                      end
            Lich::Messaging.msg('plain', "DRCT: #{outcome} Retrying for empty room.")
            return find_empty_room_search(search_rooms, idle_room, predicate, min_mana, strict_mana, max_search_attempts, false, buddy_pass_rejected)
          end

          if found_empty && check_mana && !strict_mana
            check_mana = false
            Lich::Messaging.msg('plain', 'DRCT: Empty rooms found, but not with the right mana. Going to use those anyway.')
            next
          end

          check_mana = min_mana > 0

          # Waiting at the idle room cannot help if no search room can be
          # reached, so a run of such searches ends the search even when
          # max_search_attempts is unbounded.
          unreachable_searches = reached_any ? 0 : unreachable_searches + 1
          if unreachable_searches >= MAX_UNREACHABLE_SEARCHES
            rooms = search_rooms.size == 1 ? 'the search room' : "any of the #{search_rooms.size} search rooms"
            Lich::Messaging.msg('bold', "DRCT: Could not reach #{rooms} in #{unreachable_searches} searches, stopping the search.")
            return false
          end

          if idle_room && search_attempt < max_search_attempts
            # After waiting, rooms the buddy pass rejected are worth asking again.
            rejected_by_predicate = []
            idle_room = idle_room.sample if idle_room.is_a?(Array)
            walk_to(idle_room)
            wait_time = rand(20..40)
            Lich::Messaging.msg('plain', "DRCT: Failed to find an empty room, pausing #{wait_time} seconds.")
            pause wait_time
          else
            Lich::Messaging.msg('plain', 'DRCT: Failed to find an empty room, stopping the search.')
            return false
          end
        end
      end

      private_class_method :find_empty_room_search

      def sort_destinations(target_list)
        target_list = target_list.collect(&:to_i)
        _previous, shortest_distances = Map.dijkstra(Room.current.id)
        # Pathfinding failed; hand back what was asked for rather than nothing.
        return target_list if shortest_distances.nil?

        target_list.delete_if { |room_num| shortest_distances[room_num].nil? && room_num != Room.current.id }
        # The current room is kept above even without a distance, so sort on a
        # fallback rather than handing nil to the comparator. dijkstra seeds the
        # source at 0, so this is defensive rather than a live case.
        target_list.sort_by { |room_num| shortest_distances[room_num] || Float::INFINITY }
      end

      def find_sorted_empty_room(search_rooms, idle_room, predicate = nil)
        sorted_rooms = sort_destinations(search_rooms)
        find_empty_room(sorted_rooms, idle_room, predicate)
      end

      def time_to_room(origin, destination)
        # Results are keyed by Integer room id, and dijkstra only terminates
        # early when the destination compares as an Integer.
        destination = destination.to_i
        _previous, shortest_paths = Map.dijkstra(origin, destination)
        return nil if shortest_paths.nil?

        shortest_paths[destination]
      end

      def reverse_path(path)
        path.reverse.map do |dir|
          reversed = DIRECTION_REVERSE[dir]
          unless reversed
            Lich::Messaging.msg('bold', "DRCT: No reverse direction found for '#{dir}'. Use full direction names (e.g., 'northeast' not 'ne'). Path must be an array.")
            return nil
          end
          reversed
        end
      end

      def get_hometown_target_id(hometown, target)
        hometown_data = get_data('town')[hometown]
        target_id = hometown_data[target] && hometown_data[target]['id']
        unless target_id
          Lich::Messaging.msg('plain', "DRCT: get_hometown_target_id failed first attempt for #{target} in #{hometown}. Trying again.") if $common_travel_debug
          pause 2
          hometown_data = get_data('town')[hometown]
          target_id = hometown_data[target] && hometown_data[target]['id']
          unless target_id
            Lich::Messaging.msg('plain', "DRCT: get_hometown_target_id failed second attempt for #{target} in #{hometown}. Likely target doesn't exist.") if $common_travel_debug
            target_id = nil
          else
            Lich::Messaging.msg('plain', "DRCT: get_hometown_target_id succeeded second attempt for #{target} in #{hometown}.") if $common_travel_debug
          end
        end
        Lich::Messaging.msg('plain', "DRCT: target_id = #{target_id}") if $common_travel_debug
        target_id
      end

      # Every repairer in a town, from base-town.yaml, the town's default
      # first.
      #
      # dr-scripts base-town.yaml is moving to a +repairers:+ list of
      # +{id, name}+ entries per town, whose first entry is the town's default
      # (Kamze first in Langenfirth). Until then, and for any
      # data/custom/base-town.yaml (which replaces the shipped file whole),
      # a town with no +repairers:+ list falls back to its older
      # +metal_repair:+ then +leather_repair:+ keys. So an old custom copy
      # keeps the metal NPC first in Langenfirth (Dagul), while the shipped
      # list puts Kamze first. A repairer anchored under both old keys is
      # listed once. A +repairers:+ written as one entry rather than a list
      # is taken as that one entry. An id written as quoted digits ('19093')
      # is read as the number; entries without such an id and a String name
      # are skipped.
      #
      # @param town [String, nil] town name exactly as base-town.yaml keys it;
      #   pass {DRC.get_town_name} output, as no case or short-name matching is
      #   done here
      # @return [Array<Hash{String => Object}>] new hashes, +'id'+ (Integer
      #   room id) and +'name'+ (String NPC name); empty for an unknown or nil
      #   town or a town with no repairer
      #
      # @example
      #   DRCT.town_repairers('Therenborough')
      #   #=> [{'id'=>12218, 'name'=>'Dagul'}, {'id'=>12209, 'name'=>'Kamze'}]
      #
      # @see .town_repairer
      def town_repairers(town)
        towns = get_data('town')
        repairers_in(towns && town && towns[town])
      end

      # The repairer to use in a town: the first +preferred+ name that is a
      # repairer there, else the town's default (the first of
      # {.town_repairers}, where the base-town.yaml data shapes are described).
      #
      # +preferred+ is a +town_repairer+ setting: one name or a list of names,
      # matched ignoring case and surrounding spaces. Names of repairers in
      # other towns are passed over silently, so one list can serve several
      # towns. A name that is no repairer in any town is reported on every
      # call, even when a later name matched. Anything other than a name or a
      # list of names (a per-town Hash, a number) is reported once per call
      # and the default used. No message for an unknown or nil town, or a town
      # with no repairer: the caller decides what to do instead.
      #
      # @param town [String, nil] town name exactly as base-town.yaml keys it;
      #   pass {DRC.get_town_name} output
      # @param preferred [String, Array<String>, nil] the +town_repairer+
      #   setting; nil, blank or an empty list uses the town's default
      # @return [Hash{String => Object}, nil] a new hash, +'id'+ (Integer room
      #   id) and +'name'+ (String NPC name); nil when the town has no repairer
      #   or is unknown
      #
      # @example
      #   DRCT.town_repairer('Crossing')                           #=> {'id'=>19093, 'name'=>'Catrox'}
      #   DRCT.town_repairer('Therenborough', preferred: 'kamze')  #=> {'id'=>12209, 'name'=>'Kamze'}
      #   DRCT.town_repairer(@town, preferred: @settings.town_repairer)
      #
      # @see .town_repairers
      def town_repairer(town, preferred: nil)
        candidates = town_repairers(town)
        return nil if candidates.empty?

        default = candidates.first
        names = repairer_names(preferred)
        unless names
          Lich::Messaging.msg('bold', "DRCT: town_repairer takes a name or a list of names; using #{default['name']} in #{town}.")
          return default
        end
        return default if names.empty?

        chosen = names.lazy.filter_map { |name| candidates.find { |entry| entry['name'].casecmp?(name) } }.first || default
        unknown = unknown_repairer_names(names)
        unless unknown.empty?
          listed = unknown.size == 1 ? unknown.first : "#{unknown[0..-2].join(', ')} and #{unknown.last}"
          verb = unknown.size == 1 ? 'is no repairer' : 'are no repairers'
          Lich::Messaging.msg('bold', "DRCT: town_repairer #{listed} #{verb} in base-town.yaml; using #{chosen['name']} in #{town}.")
        end
        chosen
      end

      # A town's repairers from its base-town.yaml entry, as described at
      # {.town_repairers}.
      #
      # @param data [Hash, nil] one town's base-town.yaml entry
      # @return [Array<Hash{String => Object}>] new +'id'+ / +'name'+ hashes
      # @api private
      def repairers_in(data)
        return [] unless data.is_a?(Hash)

        list = data['repairers']
        list = [list] if list.is_a?(Hash)
        list = [data['metal_repair'], data['leather_repair']] unless list.is_a?(Array) && !list.empty?
        list.filter_map { |entry| repairer_entry(entry) }
            .uniq
      end

      # One +{id, name}+ entry as {.town_repairers} returns it, or nil when
      # it has no usable id or no String name. A usable id is a positive
      # Integer room id; one written as quoted digits ('19093') is
      # converted, so a quoted and a bare copy of one repairer are listed
      # once.
      #
      # @param entry [Object] one entry from base-town.yaml
      # @return [Hash{String => Object}, nil] a new hash, or nil
      # @api private
      def repairer_entry(entry)
        return nil unless entry.is_a?(Hash) && entry['name'].is_a?(String)

        id = entry['id']
        id = id.strip.to_i if id.is_a?(String) && id.strip.match?(/\A\d+\z/)
        return nil unless id.is_a?(Integer) && id.positive?

        { 'id' => id, 'name' => entry['name'] }
      end

      # The names in a +town_repairer+ setting, stripped, blanks dropped,
      # each once (ignoring case).
      #
      # @param preferred [Object] the setting as given
      # @return [Array<String>, nil] nil when the setting is not nil, a String
      #   or a list of Strings
      # @api private
      def repairer_names(preferred)
        list = preferred.is_a?(Array) ? preferred.flatten : [preferred]
        return nil unless list.all? { |name| name.nil? || name.is_a?(String) }

        list.compact.map(&:strip).reject(&:empty?).uniq(&:downcase)
      end

      # The names that match no repairer in any town of base-town.yaml.
      #
      # @param names [Array<String>] names from {.repairer_names}
      # @return [Array<String>] the unmatched names, in the order given
      # @api private
      def unknown_repairer_names(names)
        known = get_data('town').to_h.each_value.flat_map { |data| repairers_in(data) }.map { |entry| entry['name'].downcase }
        names.reject { |name| known.include?(name.downcase) }
      end

      private_class_method :repairers_in, :repairer_entry, :repairer_names, :unknown_repairer_names
    end
  end
end
