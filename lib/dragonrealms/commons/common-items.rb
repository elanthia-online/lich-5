# frozen_string_literal: true

# Common item manipulation operations for DragonRealms.
#
# DRCI provides low-level, stateless methods for interacting with items
# in the game world: getting, putting, wearing, removing, counting,
# searching, and querying hand contents.
#
# This module should be "bottom-level" and only depend on common (DRC).
# Any modules that deal with items and something else (e.g., crafting,
# combat) should live in a separate module.
#
# ## Method Categories
#
# - **Retrieval**: {.get_item?}, {.get_item_if_not_held?}, {.get_item_safe?}
# - **Storage**: {.put_away_item?}, {.stow_item?}, {.stow_hands}
# - **Wearing**: {.wear_item?}, {.remove_item?}
# - **Tying**: {.tie_item?}, {.untie_item?}
# - **Queries**: {.in_hands?}, {.in_left_hand?}, {.in_right_hand?}, {.in_hand?}
# - **Item ids**: {.held_ids}, {.held_id}, {.id_into_hand}, {.worn_ref}
# - **Existence**: {.exists?}, {.wearing?}, {.inside?}, {.search?}
# - **Counting**: {.count_items}, {.count_item_parts}, {.count_items_in_container}
# - **Containers**: {.open_container?}, {.close_container?}, {.look_in_container}, {.rummage_container}
# - **Trash**: {.dispose_trash}
# - **Transfer**: {.give_item?}, {.accept_item?}
# - **Gem Pouches**: {.fill_gem_pouch_with_container}, {.swap_out_full_gempouch?}
#
# @see DRC Core common module
# @see EquipmentManager Higher-level gear management

require 'securerandom'
require_relative '../custom_substitutions'
require_relative '../gear_messages'

module Lich
  module DragonRealms
    module DRCI
      module_function

      # Prepends "my " to an item or container name for ownership qualification.
      #
      # Skips the prefix when the value is nil, already starts with "my ",
      # or uses item ID syntax (starts with "#").
      #
      # @param value [String, nil] item or container noun
      # @return [String, nil] qualified name, or nil if value was nil
      #
      # @example
      #   DRCI.item_ref("sword")       #=> "my sword"
      #   DRCI.item_ref("my sword")    #=> "my sword"
      #   DRCI.item_ref("#12345")       #=> "#12345"
      #   DRCI.item_ref(nil)            #=> nil
      def item_ref(value)
        return value if value.nil? || value =~ /^(my |#)/i

        "my #{value}"
      end

      # A "#<id>" item reference (the GameObj id syntax {item_ref} passes
      # through). Captures the id.
      ITEM_ID_REF_PATTERN = /\A#(\d+)\z/.freeze

      ## How to add new trash receptacles https://github.com/elanthia-online/dr-scripts/wiki/Adding-new-trash-receptacles
      # Default trash-receptacle nouns. Players extend this at runtime via the
      # +custom_trash_storage+ setting; see {trash_storage} and
      # {Lich::DragonRealms::CustomSubstitutions}.
      TRASH_STORAGE = %w[arms barrel basin basket bin birdbath bucket chamberpot gloop hole log puddle statue stump tangle tree turtle urn gelapod].freeze

      # Recognized trash-receptacle nouns: the built-in {TRASH_STORAGE} defaults
      # merged with the player's +custom_trash_storage+ additions. Lets a player
      # teach {dispose_trash} about a receptacle their town has that Lich does
      # not yet know, without a Lich release.
      #
      # @return [Array<String>] recognized trash-receptacle nouns
      # @see CustomSubstitutions.resolve
      def trash_storage
        CustomSubstitutions.resolve(:custom_trash_storage, TRASH_STORAGE, type: :names)
      end

      # A {item_bput} reply that one of the player's own replies matched and no
      # built-in pattern of that call did. Callers count it as success: +when
      # PlayerSuccess+ in a +case+, or +PlayerSuccess === result+. It is
      # otherwise the reply String itself.
      class PlayerSuccess < String; end

      # {DRC.bput} for an item command, with the replies the player listed in
      # their gear for the command's verb (its first word) tried after every
      # pattern the caller passes. Only the verbs in {GearMessages::VERBS} have
      # player replies; any other command, an item's own +transform_verb+
      # included, goes to bput unchanged.
      #
      # bput tries its patterns in order on each line, so on any one line a
      # built-in pattern -- success or failure -- wins over a player's reply.
      # bput reads every line that arrives while it waits, not only the reply
      # to this command, and a player's reply applies to every command with
      # its verb, not only its own item's. Each is matched as written, at the
      # start of a line ({GearMessages.reply_pattern}), so it only ends the wait
      # on a line that begins with that exact text.
      #
      # When a player's reply ended the wait, the result comes back as a
      # {PlayerSuccess}: one of the player's patterns matches the returned text
      # and none of the caller's patterns does ({player_match?}).
      #
      # @param command [String] the command to send; its first word selects
      #   the player's replies
      # @param patterns [Array<Hash, Regexp, String, Array>] bput's own
      #   arguments: an optional options Hash first, then patterns or lists of
      #   patterns, in bput's order
      # @return [String, PlayerSuccess] bput's reply
      # @example
      #   case DRCI.item_bput("remove my cloak", DRCI::REMOVE_ITEM_SUCCESS_PATTERNS, DRCI::REMOVE_ITEM_FAILURE_PATTERNS)
      #   when *DRCI::REMOVE_ITEM_SUCCESS_PATTERNS, DRCI::PlayerSuccess then true
      #   else false
      #   end
      def item_bput(command, *patterns)
        verb = command.to_s[/\A\s*(\w+)/, 1]&.downcase
        player = GearMessages::VERBS.include?(verb) ? GearMessages.patterns(verb) : []
        return DRC.bput(command, *patterns) if player.empty?

        result = DRC.bput(command, *patterns, *player)
        player_match?(result, patterns, player) ? PlayerSuccess.new(result).freeze : result
      end

      # Whether +result+, a reply from a bput that was given the +player+
      # patterns after the caller's +patterns+, came from a player's reply: a
      # player pattern matches it (so it is not the empty no-match reply), and
      # none of the caller's patterns does.
      #
      # A player pattern runs to the end of the line
      # ({GearMessages.reply_pattern}), so when a reply wins, bput returns the
      # whole line -- the line every caller pattern was tried on first and
      # missed. The recheck therefore cannot hide a player's win, even for an
      # end-anchored caller pattern, and a caller's later +case+ branches that
      # test its own patterns cannot claim a {PlayerSuccess}.
      #
      # A reply a built-in pattern won is counted as the player's only if its
      # matched text also begins with a whole player reply and the built-in
      # pattern does not match its own match text; that second check is why
      # common_items_item_bput_spec.rb keeps the Regexp constants and +/.../+
      # literals in this file and equipmanager.rb free of the forms that do
      # not (it does not see String or run-time patterns).
      #
      # @param result [String, nil] bput's reply
      # @param patterns [Array] the caller's bput arguments
      # @param player [Array<Regexp>] the player's patterns
      # @return [Boolean]
      # @api private
      def player_match?(result, patterns, player)
        return false unless player.any? { |pattern| pattern.match?(result) }

        # The conversion bput applies to a non-Regexp pattern.
        built_in = patterns.flatten.reject { |item| item.is_a?(Hash) }.map { |item| item.is_a?(Regexp) ? item : /#{item}/i }
        built_in.none? { |pattern| pattern.match?(result) }
      end

      DROP_TRASH_SUCCESS_PATTERNS = [
        /^You drop/,
        /^You put/,
        /^You spread .* on the ground/,
        /smashing it to bits/,
        # The next message is when item crumbles when leaves your hand, like a moonblade.
        /^As you open your hand to release the/,
        /^You toss .* at the domesticated gelapod/,
        /^You feed .* a bit warily to the domesticated gelapod/
      ].freeze

      DROP_TRASH_FAILURE_PATTERNS = [
        /^What were you referring to/,
        /^I could not find/,
        /^But you aren't holding that/,
        /^Perhaps you should be holding that first/,
        /^You're kidding, right/,
        /^You can't do that/,
        /No littering/, # A guard steps over to you and says, "No littering in the bank."
        /^Where do you want to put that/,
        /^You really shouldn't be loitering/,
        /^You don't seem to be able to move/,
        # You may get the next message if you've been cursed and unable to let go of items.
        # Find a Cleric to uncurse you.
        /^Oddly, when you attempt to stash it away safely/,
        /^You need something in your right hand/,
        /^You can't put that there/,
        /^The domesticated gelapod glances warily at/, # deeds
        /^You should empty it out, first./ # container with items
      ].freeze

      # A PUT's reply when the game has nothing by the container's name.
      DISPOSE_TARGET_NOT_FOUND = /^What were you referring to|^I could not find/

      # Messages that when trying to drop an item you're warned.
      # To continue you must retry the command.
      DROP_TRASH_RETRY_PATTERNS = [
        # You may get the next message if the item would be damaged upon dropping.
        /^If you still wish to drop it/,
        /would damage it/,
        # You may get the next messages when an outdated item is updated upon use.
        # "Something appears different about the <item>, perhaps try doing that again."
        # Example: https://elanthipedia.play.net/Item:Leather_lotion
        /^Something appears different about/,
        /perhaps try doing that again/
      ].freeze

      # The worn trash can verb's first lines. dispose_trash no longer waits for
      # these (see {flush_worn_trashcan}); kept for scripts that refer to them.
      WORN_TRASHCAN_VERB_PATTERNS = [
        /^You drum your fingers/,
        /^You pull a lever/,
        /^You poke your finger around/
      ].freeze

      # A worn bucket's flush, from the TAP that empties it:
      #   You drum your fingers on the bucket rhythmically.
      #   After a moment, a dull *THUD* echoes from within the bucket.
      # The first TAP after a put usually only primes it ({WORN_TRASHCAN_TAP_AGAIN});
      # a TAP within 30 seconds of another flushes at once.
      # Anchored, with optional asterisks (an older capture has "a dull THUD").
      WORN_TRASHCAN_FLUSHED = /^After a moment, a dull \*?THUD\*? echoes from within/.freeze
      # The first TAP of a pair: "[OOC: TAP the bucket again within the next 30
      # seconds to flush it.]".
      WORN_TRASHCAN_TAP_AGAIN = /again within the next \d+ seconds to flush it/.freeze
      # Replies to the verb of a worn trash can whose flush has no known
      # confirming line. They are worked as before: the verb twice, then
      # counted as emptied.
      WORN_TRASHCAN_UNCONFIRMED = [
        /^You pull a lever/,
        /^You poke your finger around/
      ].freeze
      # Pairs of verb uses a worn trash can gets to flush before the item is
      # taken back out of it.
      WORN_TRASHCAN_FLUSH_ROUNDS = 2

      GET_ITEM_SUCCESS_PATTERNS = [
        /you draw (?!\w+'s wounds)/i,
        /^You get/,
        /^You pick/,
        /^You pluck/,
        /^You slip/,
        /^You scoop/,
        /^You deftly remove/,
        /^You are already holding/,
        /^You fade in for a moment as you/,
        /^You carefully lift/,
        /^You carefully remove .* from the bundle/,
        /^With a flick of your wrist, you stealthily unsheath/
      ].freeze

      GET_ITEM_FAILURE_PATTERNS = [
        /^A magical force keeps you from grasping/,
        /^You'll need both hands free/,
        /^You need both hands free/,
        /^You need a free hand/,
        /^You can't pick that up with your hand that damaged/,
        /^Your (left|right) hand is too injured/,
        /^You just can't/,
        /^You stop as you realize the .* is not yours/,
        /^You can't reach that from here/, # on a mount like a flying carpet
        /^You don't seem to be able to move/,
        /^You should untie/,
        /^You can't do that/,
        /^Get what/,
        /^I could not/,
        /^What were you/,
        /already in your inventory/, # wearing it
        /needs to be tended to be removed/, # ammo lodged in you
        /push you over the item limit/, # you're at item capacity
        /rapidly decays away/, # item disappears when try to get it
        /cracks and rots away/, # item disappears when try to get it
        /^You should stop practicing your Athletics skill before you do that/
      ].freeze

      WEAR_ITEM_SUCCESS_PATTERNS = [
        /^You put/,
        /^You pull/,
        /^You sling/,
        /^You attach/,
        /^You strap/,
        /^You slide/,
        /^You spin/,
        /^You slip/,
        /^You place/,
        /^You hang/,
        /^You tug/,
        /^You struggle/,
        /^You squeeze/,
        /^You manage/,
        /^You gently place/,
        /^You toss one strap/,
        /^You carefully loop/,
        /^You work your way into/,
        /^You are already wearing/,
        /^Gritting your teeth, you grip/,
        /^You expertly sling the/,
        /put it on/, # weird clerical collar thing, trying to make it a bit generic
        /slide effortlessly onto your/,
        /^You carefully arrange/,
        /^A brisk chill rushes through you as you wear/, # some hiro bearskin gloves interlaced with strips of ice-veined leather
        /^You drape/,
        /You lean over and slip your feet into the boots./, # a pair of weathered barkcloth boots lined in flannel,
        /^You reach down and step into/, # pair of enaada boots clasped by asharsh'dai
        /Gritting your teeth/ # Gritting your teeth, you grip each of your heavy combat boots in turn by the straps, and drive your feet into them for a secure fit.
      ].freeze

      WEAR_ITEM_FAILURE_PATTERNS = [
        /^You can't wear/,
        /^You (need to|should) unload/,
        /close the fan/,
        /^You don't seem to be able to move/,
        /^Wear what/,
        /^I could not/,
        /^What were you/
      ].freeze

      # The game's reply when the item is already tied: counts as success, but
      # {.tie_item_result} reports it as +:already_tied+.
      TIE_ITEM_ALREADY_TIED_PATTERN = /has already been tied off/.freeze

      # Success replies: "You tie up the soft gem pouch.", "You carefully tie
      # ...", "You attach <item> to a strap on your <belt>." The verb must come
      # right after "You" (one -ly adverb allowed) and be the whole word, so
      # lines that only contain "tie" ("You untie ...", "...tactical
      # abilities...", "...tied with...") can't pass for the reply while bput
      # waits for it.
      TIE_ITEM_SUCCESS_PATTERNS = [
        /^You (?:\w+ly )?tie\b/,
        /^You attach/,
        TIE_ITEM_ALREADY_TIED_PATTERN
      ].freeze

      # Success replies to a bare TIE (no container), which ties a container
      # off: {TIE_ITEM_SUCCESS_PATTERNS} without "You attach", which answers
      # only TIE ... TO ... ("You attach <item> to a strap on your <belt>.").
      # WEAR answers "You attach a soft gem pouch to your belt." too, and a
      # WEAR that returned early (its bput matched a combat line such as "You
      # manage to remain upright!") leaves that reply for the TIE sent next.
      # Read as the TIE's success, it marked an empty, untied pouch as tied.
      TIE_OFF_SUCCESS_PATTERNS = (TIE_ITEM_SUCCESS_PATTERNS - [/^You attach/]).freeze

      # The game's reply when asked to tie off an empty container: nothing is
      # tied (see {.tie_item_result}).
      TIE_ITEM_EMPTY_PATTERN = /Tie it off when it's empty\?/.freeze

      TIE_ITEM_FAILURE_PATTERNS = [
        /^There's no more free ties/,
        /^Tie what/,
        /^You are a little too busy/,
        /^You don't seem to be able to move/,
        /^You must be holding/,
        /^Your wounds hinder your ability to do that/,
        /close the fan/,
        /doesn't seem to fit/
      ].freeze

      UNTIE_ITEM_SUCCESS_PATTERNS = [
        /^You remove/,
        /You untie/i
      ].freeze

      UNTIE_ITEM_FAILURE_PATTERNS = [
        /^You don't seem to be able to move/,
        /^You fumble with the ties/,
        /^You are a little too busy/,
        /^You are a bit too busy/,
        /^Untie what/,
        /^What were you referring/
      ].freeze

      REMOVE_ITEM_SUCCESS_PATTERNS = [
        /^Dropping your shoulder/,
        /^The .* slide/,
        /^Without any effort/,
        /^You .* slide/,
        /^You detach/,
        /^You loosen/,
        /^You pull/,
        /^You.*remove/,
        /^You slide/,
        /^You sling/,
        /^You slip/,
        /^You struggle/,
        /^You take/,
        /you tug/i,
        /^You untie/,
        /^You yank/, # You yank your sling off your belt and place the finger loop of the retention cord over one of your fingers.
        /as you remove/,
        /slide themselves off of your/,
        /you manage to loosen/,
        /you unlace/,
        /^You slam the heels/,
        /^You work your way out/,
        /^Grunting with momentary exertion/, # Grunting with momentary exertion, you grip each of your heavy combat boots in turn by the heel, and pull them off.
        /^With masterful grace, you ready/,
        /^A brisk chill leaves you as you/ # cold-enchanted items (e.g., ice-veined leather gloves)
      ].freeze

      REMOVE_ITEM_FAILURE_PATTERNS = [
        /^You'll need both hands free/,
        /^You need a free hand/,
        /^You aren't wearing/,
        /^You don't seem to be able to move/,
        /^Remove what/,
        /^I could not/,
        /^What were you/
      ].freeze

      # Success patterns for the SHEATH verb.
      #
      # Matches game output when a weapon is successfully sheathed into
      # a scabbard, sheath, or harness. Also splatted into
      # {PUT_AWAY_ITEM_SUCCESS_PATTERNS} because STOW can trigger
      # sheath responses when the default storage is a sheath.
      #
      # @example Matches
      #   "Sheathing your sword, you put it away."
      #   "You sheath your sword in your scabbard."
      #   "With fluid and stealthy movements you slip the sabre into your harness."
      #
      # @see SHEATH_ITEM_FAILURE_PATTERNS
      SHEATH_ITEM_SUCCESS_PATTERNS = [
        /^Sheathing/,
        /^You sheath/,
        /^You secure your/,
        /^You slip/,
        /^You hang/,
        /^You (easily )?strap/,
        /^With a flick of your wrist,? you stealthily sheath/,
        /^With fluid and stealthy movements you slip/,
        /^The .* slides easily/
      ].freeze

      # Failure patterns for the SHEATH verb.
      #
      # @example Matches
      #   "Sheath your sword where?"
      #   "There's no room for that."
      #
      # @see SHEATH_ITEM_SUCCESS_PATTERNS
      SHEATH_ITEM_FAILURE_PATTERNS = [
        /^Sheath your .* where/,
        /^There's no room/,
        /is too small to hold that/,
        /is too wide to fit/,
        /^Your (left|right) hand is too injured/
      ].freeze

      # Success patterns for putting an item away via PUT or STOW.
      #
      # Includes {SHEATH_ITEM_SUCCESS_PATTERNS} because STOW can trigger
      # sheath responses when the default storage is a sheath/harness.
      #
      # @see PUT_AWAY_ITEM_FAILURE_PATTERNS
      # @see SHEATH_ITEM_SUCCESS_PATTERNS
      PUT_AWAY_ITEM_SUCCESS_PATTERNS = [
        /^You put your .* in/,
        /^You hold out/,
        /^You stuff/,
        /^You tuck/,
        /^You open your pouch and put/,
        /^You guide your/i, # puppy storage
        /^You nudge your/i, # monkey storage
        # The next message is when item crumbles when stowed, like a moonblade.
        /^As you open your hand to release the/,
        # You're a thief and you binned a stolen item.
        /nods toward you as your .* falls into the .* bin/,
        /^You add/,
        /^You rearrange/,
        /^You combine the stacks/,
        /^You secure/,
        # The following are success messages for putting an item in a container OFF your person.
        /^You drop/i,
        /^You set/i,
        /^You put/i,
        /^You carefully fit .* into your bundle/,
        /^You gently set/,
        # Sheath patterns included because STOW can trigger sheath responses.
        *SHEATH_ITEM_SUCCESS_PATTERNS,
        /^You toss .* into/ # You toss the alcohol into the bowl and mix it in thoroughly
      ].freeze

      PUT_AWAY_ITEM_FAILURE_PATTERNS = [
        /^Stow what/,
        /^I can't find your container for stowing things in/,
        /^Please rephrase that command/,
        /^What were you referring to/,
        /^I could not find what you were referring to/,
        /^There isn't any more room in/,
        /^There's no room/,
        /^(The|That).* too heavy to go in there/,
        /^You (need to|should) unload/,
        /^You can't do that/,
        /^You just can't get/,
        /^You can't put items/,
        /^You can only take items out/,
        /^You don't seem to be able to move/,
        /^Perhaps you should be holding that first/,
        /^Containers can't be placed in/,
        /^The .* is not designed to carry anything/,
        /^You can't put that.*there/,
        /^Weirdly, you can't manage .* to fit/,
        /^\[Containers can't be placed in/,
        /even after stuffing it/,
        /is too .* to (fit|hold)/,
        /no matter how you arrange it/,
        /close the fan/,
        /to fit in the/,
        /doesn't seem to want to leave you/, # trying to put a pet in a home within a container
        # You may get the next message if you've been cursed and unable to let go of items.
        # Find a Cleric to uncurse you.
        /Oddly, when you attempt to stash it away safely/,
        /completely full/,
        /That doesn't belong in there!/,
        /exerts a steady force preventing/
      ].freeze

      # Messages that when trying to put away an item you're warned.
      # To continue you must retry the command.
      PUT_AWAY_ITEM_RETRY_PATTERNS = [
        # You may get the next messages when an outdated item is updated upon use.
        # "Something appears different about the <item>, perhaps try doing that again."
        # Example: https://elanthipedia.play.net/Item:Leather_lotion
        /Something appears different about/,
        /perhaps try doing that again/
      ].freeze

      # The {PUT_AWAY_ITEM_FAILURE_PATTERNS} entries meaning the item is not
      # in hand: {.put_away_item_result} gives +:not_holding+. Each grouping
      # below is selected from that array by source, so it holds the same
      # Regexp objects; the array itself is unchanged.
      PUT_AWAY_ITEM_NOT_HOLDING_PATTERNS = PUT_AWAY_ITEM_FAILURE_PATTERNS.select do |pattern|
        ['^Perhaps you should be holding that first'].include?(pattern.source)
      end.freeze

      # The {PUT_AWAY_ITEM_FAILURE_PATTERNS} entries meaning the game found no
      # such item or container: {.put_away_item_result} gives +:missing+.
      PUT_AWAY_ITEM_MISSING_PATTERNS = PUT_AWAY_ITEM_FAILURE_PATTERNS.select do |pattern|
        [
          '^What were you referring to',
          '^I could not find what you were referring to',
          '^Stow what',
          "^I can't find your container for stowing things in"
        ].include?(pattern.source)
      end.freeze

      # The {PUT_AWAY_ITEM_FAILURE_PATTERNS} entries meaning the container is
      # full, or the item is too big or heavy for it: {.put_away_item_result}
      # gives +:no_room+.
      PUT_AWAY_ITEM_NO_ROOM_PATTERNS = PUT_AWAY_ITEM_FAILURE_PATTERNS.select do |pattern|
        [
          "^There isn't any more room in",
          "^There's no room",
          'completely full',
          '^(The|That).* too heavy to go in there',
          'is too .* to (fit|hold)',
          "^Weirdly, you can't manage .* to fit",
          'even after stuffing it',
          'no matter how you arrange it'
        ].include?(pattern.source)
      end.freeze

      STOW_ITEM_SUCCESS_PATTERNS = [
        *GET_ITEM_SUCCESS_PATTERNS,
        *PUT_AWAY_ITEM_SUCCESS_PATTERNS
      ].freeze

      STOW_ITEM_FAILURE_PATTERNS = [
        *GET_ITEM_FAILURE_PATTERNS,
        *PUT_AWAY_ITEM_FAILURE_PATTERNS
      ].freeze

      STOW_ITEM_RETRY_PATTERNS = [
        *PUT_AWAY_ITEM_RETRY_PATTERNS
      ].freeze

      #########################################
      # WIELD/SHEATH/SWAP/UNLOAD PATTERNS
      #########################################

      # Success patterns for the WIELD verb.
      #
      # Matches game output when a weapon is successfully drawn from
      # a sheath, scabbard, or harness.
      #
      # @example Matches
      #   "You draw your sword from your scabbard."
      #   "You deftly remove a dagger from your thigh sheath."
      #   "With a flick of your wrist, you stealthily unsheath your weapon."
      #
      # @see WIELD_ITEM_FAILURE_PATTERNS
      WIELD_ITEM_SUCCESS_PATTERNS = [
        /you draw (?!\w+'s wounds)/i,
        /^You deftly remove/,
        /^You slip/,
        /^With a flick of your wrist,? you stealthily unsheath/,
        /^With fluid and stealthy movements you draw/,
        /^The .* slides easily out/
      ].freeze

      # Failure patterns for the WIELD verb.
      #
      # @see WIELD_ITEM_SUCCESS_PATTERNS
      WIELD_ITEM_FAILURE_PATTERNS = [
        /^Wield what/,
        /^Your (left|right) hand is too injured/
      ].freeze

      # Success patterns for the SWAP verb (hand swap).
      #
      # Matches game output when items are successfully swapped
      # between left and right hands.
      #
      # @example Matches
      #   "You move a steel sword to your left hand."
      #
      # @see SWAP_HANDS_FAILURE_PATTERNS
      SWAP_HANDS_SUCCESS_PATTERNS = [
        /^You move/
      ].freeze

      # Failure patterns for the SWAP verb (hand swap).
      #
      # @see SWAP_HANDS_SUCCESS_PATTERNS
      SWAP_HANDS_FAILURE_PATTERNS = [
        /^Will alone cannot conquer the paralysis/
      ].freeze

      # Success patterns for the UNLOAD verb.
      #
      # Matches game output when a ranged weapon is successfully unloaded.
      # Includes both visible and hidden unloading messages, as well as
      # the case where ammo falls to the ground (hands full).
      #
      # @example Matches
      #   "You unload the crossbow."
      #   "Your bolt falls from your crossbow to your feet."
      #   "As you release the string, the arrow tumbles to the ground."
      #   "You remain concealed by your surroundings, convinced that your unloading of the crossbow went unobserved."
      #
      # @see UNLOAD_WEAPON_FAILURE_PATTERNS
      # The game may prepend an aim/firing timer tag to the unload line, e.g.
      #   "<dialogData id='AimTimerDialog'><timer id='firingTimer' value='0' /> </dialogData>You unload the shortbow."
      # The optional `(?:<dialogData.*?<\/dialogData>)?` prefix lets the patterns
      # match whether or not the tag is present, without assuming its inner values.
      #
      # DRC.bput returns only the text a pattern matched, and
      # EquipmentManager#unload_weapon reads the ammo noun ("the arrow
      # tumbles") and the energy-bow fade from that text, so the release
      # pattern runs to the end of the line.
      UNLOAD_WEAPON_SUCCESS_PATTERNS = [
        /^(?:<dialogData.*?<\/dialogData>)?You unload/,
        /^Your .* fall.*to your feet\.$/,
        /As you release the string.*/,
        /^(?:<dialogData.*?<\/dialogData>)?You .* unloading/
      ].freeze

      # Failure patterns for the UNLOAD verb.
      #
      # @see UNLOAD_WEAPON_SUCCESS_PATTERNS
      UNLOAD_WEAPON_FAILURE_PATTERNS = [
        /But your .* isn't loaded/,
        /You can't unload such a weapon/,
        /You don't have a ranged weapon to unload/,
        /You must be holding the weapon to do that/
      ].freeze

      RUMMAGE_SUCCESS_PATTERNS = [
        /^You rummage through .* and see (.*)\./,
        /^In the .* you see (.*)\./,
        /there is nothing/i
      ].freeze

      RUMMAGE_FAILURE_PATTERNS = [
        /^You don't seem to be able to move/,
        /^I could not find/,
        /^I don't know what you are referring to/,
        /^What were you referring to/
      ].freeze

      TAP_SUCCESS_PATTERNS = [
        /^You tap\s(?!into).*/, # The `.*` is needed to capture entire phrase. Methods parse it to know if an item is worn, stowed, etc.
        /^You (thump|drum) your finger/, # You tapped an item with fancy verbiage, ohh la la!
        /^As you tap/, # As you tap a large ice-veined leather and flamewood surveyor's case
        /^The orb is delicate/, # You tapped a favor orb
        /^You .* on the shoulder/, # You tapped someone
        /^You suddenly forget what you were doing/ # "tap my tessera" messaging when hands are full
      ].freeze

      TAP_FAILURE_PATTERNS = [
        /^You don't seem to be able to move/,
        /^I could not find/,
        /^I don't know what you are referring to/,
        /^What were you referring to/
      ].freeze

      OPEN_CONTAINER_SUCCESS_PATTERNS = [
        /^You open/,
        /^You slowly open/,
        /^The .* opens/,
        /^You unbutton/,
        /([Ii]t's|is) already open/,
        /^You spread your arms, carefully holding your bag well away from your body/
      ].freeze

      OPEN_CONTAINER_FAILURE_PATTERNS = [
        /^Please rephrase that command/,
        /^What were you referring to/,
        /^I could not find what you were referring to/,
        /^You don't want to ruin your spell just for that do you/,
        /^It would be a shame to disturb the silence of this place for that/,
        /^This is probably not the time nor place for that/,
        /^You don't seem to be able to move/,
        /^There is no way to do that/,
        /^You can't do that/,
        /^Open what/
      ].freeze

      CLOSE_CONTAINER_SUCCESS_PATTERNS = [
        /^You close/,
        /^You quickly close/,
        /^You pull/,
        /is already closed/
      ].freeze

      CLOSE_CONTAINER_FAILURE_PATTERNS = [
        /^Please rephrase that command/,
        /^What were you referring to/,
        /^I could not find what you were referring to/,
        /^You don't want to ruin your spell just for that do you/,
        /^It would be a shame to disturb the silence of this place for that/,
        /^This is probably not the time nor place for that/,
        /^You don't seem to be able to move/,
        /^There is no way to do that/,
        /^You can't do that/
      ].freeze

      CONTAINER_IS_CLOSED_PATTERNS = [
        /^But that's closed/,
        /^That is closed/,
        /^While it's closed/
      ].freeze

      LOWER_SUCCESS_PATTERNS = [
        /^You lower/,
        # The next message is when item crumbles when leaves your hand, like a moonblade.
        /^As you open your hand to release the/
      ].freeze

      LOWER_FAILURE_PATTERNS = [
        /^You don't seem to be able to move/,
        /^But you aren't holding anything/,
        /^Please rephrase that command/,
        /^What were you referring to/,
        /^I could not find what you were referring to/
      ].freeze

      LIFT_SUCCESS_PATTERNS = [
        /^You pick up/
      ].freeze

      LIFT_FAILURE_PATTERNS = [
        /^There are no items lying at your feet/,
        /^What did you want to try and lift/,
        /can't quite lift it/,
        /^You are not strong enough to pick that up/,
        /^You need a free hand/
      ].freeze

      GIVE_ITEM_SUCCESS_PATTERNS = [
        /has accepted your offer/,
        /your ticket and are handed back/,
        /Please don't lose this ticket!/,
        /^You hand .* gives you back a repair ticket/,
        /^You hand .* your ticket and are handed back/
      ].freeze

      GIVE_ITEM_FAILURE_PATTERNS = [
        /I don't repair those here/,
        /There isn't a scratch on that/,
        /give me a few more moments/,
        /I will not repair something that isn't broken/,
        /I can't fix those/,
        /has declined the offer/,
        /^Your offer to .* has expired/,
        /^You may only have one outstanding offer at a time/,
        /^What is it you're trying to give/,
        /Lucky for you!  That isn't damaged!/
      ].freeze

      # What a repairer says when you can't pay. Matched only as the giver's
      # own speech (see .give_item_reply_pattern), never on its own, so
      # another player repeating it can't end a give.
      # - Verrys: "Sorry, sir, but you don't have the coin for that." (log of
      #   2026-12-11; dr-scripts crossing-repair.lic NO_COIN)
      # - Catrox and Granzer: "You will need more coin if I am to be repairing
      #   that!" (log of 2026-12-09; crossing-repair.lic NO_COIN). The shorter
      #   prefix also covers the society clerks' "You will need more coin
      #   before I'll repair that." (dr-scripts spec/workorders_spec.rb only;
      #   unverified in a log), which comes on the first give.
      GIVE_ITEM_NO_COIN_PHRASES = [
        "you don't have the coin for that",
        "You will need more coin"
      ].freeze

      # A repairer refusing the kind of item, matched as the giver's own
      # speech. Source: dr-scripts crossing-repair.lic, data/base-crafting.yaml
      # and spec/taskmaster_spec.rb ('Rangu says, "I don't work on those
      # here."'); no dated log (unverified).
      GIVE_ITEM_NOT_WORKED_PHRASES = [
        "I don't work on those here"
      ].freeze

      # Handing over a holy weapon. Text from dr-scripts crossing-repair.lic
      # (commit 5fd40f15, 2018, "Handle holy weapons"), no dated log. The ^
      # assumes it is a game line with no speaker, so speech can't fake it;
      # that framing is unverified. Should the line start otherwise, the give
      # times out and returns nil, as it did before this pattern.
      GIVE_ITEM_HOLY_WEAPON_PATTERN = /^You can't hand this weapon to another person!/.freeze

      #########################################
      # GEM POUCH FILL PATTERNS
      #########################################

      FILL_POUCH_SUCCESS_PATTERNS = [
        /^You open/,
        /^You fill your/,
        /^There aren't any gems/
      ].freeze

      # The game's tie-it-up reply comes after another sentence on the same
      # line. FILL gets:
      #   The soft gem pouch is too valuable to leave untied.  You'll need to
      #     tie it up before putting more gems inside.
      # and STOW of a gem gets:
      #   You've already got a wealth of gems in there!  You'd better tie it
      #     up before putting more gems inside.
      # `^[^"]*?` allows that lead-in but no quote before the phrase, so
      # speech ("Someone says, \"...") can't fake it; trade.lic's STOW uses
      # the same form. bput returns the text from the line start to the end
      # of the match, which the `case` in fill_gem_pouch_with_container
      # matches again.
      FILL_POUCH_NEEDS_TIE_PATTERNS = [
        /^[^"]*?You'd better tie it up before putting/,
        /^[^"]*?You'll need to tie it up before/
      ].freeze

      FILL_POUCH_FULL_PATTERN = /is too full to fit/.freeze
      # Prefix of the Flags key fill_gem_pouch_with_container adds for
      # FILL_POUCH_FULL_PATTERN while it runs, to catch a pouch that fills up
      # partway through a fill. The method resets the flag and deletes it when
      # the call ends, including on an error, so each call registers its own
      # key: this prefix plus a random suffix. Under a common name such as
      # 'pouch-full' it would remove another script's flag of that name, and
      # under one fixed name two overlapping calls would share it, so the call
      # that ended first would delete the other's flag and the other would
      # miss its pouch filling up.
      FILL_POUCH_FULL_FLAG_PREFIX = 'drci-pouch-full'

      FILL_POUCH_FAILURE_PATTERNS = [
        /^Please rephrase that command/,
        /^What were you referring to/
      ].freeze

      #########################################
      # INVENTORY BELT PATTERNS
      #########################################

      INV_BELT_START_PATTERN = /^All of your items worn attached to the belt:/.freeze
      INV_BELT_END_PATTERN = /^\[Use INVENTORY HELP/.freeze

      #########################################
      # TRASH ITEM
      #########################################

      # Disposes of an item by putting it in a trash receptacle.
      #
      # Tries multiple disposal strategies in order: worn trashcan,
      # room meta-tagged trashcan, room objects matching known trash
      # receptacles, and finally drops the item on the ground.
      #
      # A worn bucket's flush is confirmed by its "*THUD*". When it doesn't
      # flush, the item is taken back out and goes on to the room's trash or,
      # failing that, the floor here, with a message saying so: left in the
      # bucket, it would be thrown out onto the floor about five minutes
      # later, wherever the character is by then.
      #
      # Room trash first (opt-in): with a worn trashcan and +room_first+
      # (or, when the caller leaves +room_first+ nil, the character setting
      # +prefer_room_trash: true+), the room's trash is tried before the worn
      # trashcan: room meta-tagged trashcan, then room objects, then the worn
      # trashcan, then the floor. A room receptacle that shares the worn
      # trashcan's noun is skipped, since an untargeted "put ... in bucket"
      # could reach the worn bucket and sit there unflushed. Without a worn
      # trashcan the order is the same either way.
      #
      # @param item [String] item noun to dispose of
      # @param worn_trashcan [String, nil] worn container for trash (e.g., "shroud")
      # @param worn_trashcan_verb [String, nil] verb to activate the worn trashcan after use
      # @param retries [Integer] remaining retry attempts before giving up (default 3)
      # @param room_first [Boolean, nil] true tries the room's trash before
      #   the worn trashcan, false never does; nil (the default) follows the
      #   +prefer_room_trash+ setting ({prefer_room_trash?}), read from the
      #   character's setup YAML (Char-setup.yaml) or its includes; a flex
      #   profile a script loads (Char-hunt.yaml) is not read
      # @return [Boolean, nil] true if disposed, false if failed, nil if item is nil or not held
      #
      # The item is fetched only here, before the first command. Once it is in
      # hand, no later step GETs it again: +get my <noun>+ would take a
      # same-named item from inventory and trash that instead. If a command
      # goes unanswered, the hands decide: the item left the hand (the reply
      # was lost) counts as disposed, and an item still in hand moves on to
      # the next way of disposing of it.
      #
      # @example Dispose using room trash bins
      #   DRCI.dispose_trash("rock")
      #
      # @example Dispose into a worn trashcan
      #   DRCI.dispose_trash("rock", "shroud", "tap")
      #
      # @example Room trash if there is any, else the worn trashcan
      #   DRCI.dispose_trash("rock", "bucket", "tap", room_first: true)
      def dispose_trash(item, worn_trashcan = nil, worn_trashcan_verb = nil, retries: 3, room_first: nil)
        return unless item
        return false if dispose_retries_exhausted?(retries)
        return unless DRCI.get_item_if_not_held?(item)

        room_first = worn_trashcan ? prefer_room_trash? : false if room_first.nil?
        before = dispose_item_hands(item).values.map(&:first).compact
        disposed = dispose_held_trash(item, worn_trashcan, worn_trashcan_verb, retries: retries, room_first: room_first)
        (before - held_ids).each { |id| note_thrown_away(id) } if disposed == true
        disposed
      end

      # Most ids {thrown_away?} keeps; the oldest goes first.
      # One taskmaster bin can be up to 300 pieces.
      THROWN_AWAY_IDS_MAX = 512
      THROWN_AWAY_LOCK = Mutex.new

      # Records that the item with this id was thrown away, so code that
      # remembers item ids (DRCC's crafting memo) never fetches it again: a
      # GET by its id would take it back out of a trash can that didn't
      # flush, or up off the floor. {dispose_trash} calls this for every item
      # it disposes of; a script that bins an item by itself should too.
      #
      # @param id [String, Integer] the item's id, with or without "#"
      # @return [void]
      def note_thrown_away(id)
        id = id.to_s.delete_prefix('#')
        return if id.empty?

        THROWN_AWAY_LOCK.synchronize do
          @thrown_away_ids ||= []
          @thrown_away_ids.delete(id)
          @thrown_away_ids << id
          @thrown_away_ids.shift while @thrown_away_ids.size > THROWN_AWAY_IDS_MAX
        end
      end

      # Forgets every id {note_thrown_away} recorded.
      #
      # @return [void]
      # @api private
      def clear_thrown_away
        THROWN_AWAY_LOCK.synchronize { @thrown_away_ids = [] }
      end

      # Whether the item with this id was thrown away ({note_thrown_away}).
      #
      # @param id [String, Integer] the item's id, with or without "#"
      # @return [Boolean]
      def thrown_away?(id)
        id = id.to_s.delete_prefix('#')
        THROWN_AWAY_LOCK.synchronize { Array(@thrown_away_ids).include?(id) }
      end

      # A leading article on an inventory feed item's long name ("some dried
      # red flowers").
      FEED_NAME_ARTICLE = /\A(?:an?|some|the)\s+/i.freeze

      # The reply to `count #<id>` of a stack: "You count out 25 pieces of
      # material there."
      STACK_COUNT_PATTERN = /^You count out (\d+) pieces/.freeze

      # The start of the reply to `count #<id>` of a stack of one piece:
      # "There is only one part left of the burnt incense."
      STACK_ONE_PART = 'There is only one part'

      # Replies to `count #<id>`: the count, one part, or nothing by that id.
      STACK_COUNT_REPLIES = [STACK_COUNT_PATTERN, /^#{STACK_ONE_PART}/, /^I could not find/, /^What were you/].freeze

      # An inventory feed item's full name: its long name, else its short
      # name, without the leading article, lowercased.
      #
      # @param item [Lich::Common::Inventory::Item]
      # @return [String] e.g. "dried red flowers"
      # @example Feed item long="some dried red flowers"
      #   DRCI.feed_full_name(item) #=> "dried red flowers"
      def feed_full_name(item)
        (item.long || item.name).to_s.sub(FEED_NAME_ARTICLE, '').strip.downcase
      end

      # Whether a get by id reaches an inventory feed item: it sits in an
      # open container ("in" relation), was not thrown away ({thrown_away?}),
      # and neither its container nor any container around that one
      # ({reachable_feed_bags?}) is closed, reached another way (an eddy's
      # +in_selector+) or a trash can.
      #
      # Every container up the chain counts, not only the item's own: the
      # feed gives an +in_selector+ only to the eddy itself, not to a barrel
      # or pouch inside it, yet for an item in such a pouch `get #<id>` and
      # `get #<id> from my portal` answer "What were you referring to?" (in
      # game, 2026-12-01 and 2026-12-05; lich-5#2756). A pouch inside a
      # closed container or a trash can is out of reach the same way its
      # own contents would be.
      #
      # The crafting bag ({crafting_bag_id}) is never taken for a trash can,
      # whatever its noun: a "basket" can be a crafting bag, and herbs in it,
      # or in a pouch in it, are reached by id.
      #
      # @param item [Lich::Common::Inventory::Item]
      # @param crafting_bag [String, nil] the crafting bag's id, without "#";
      #   {crafting_bag_id} unless given ({stacks_named} and {carried_named}
      #   read it once per listing)
      # @return [Boolean]
      # @example An infuser stone in a wallet inside an eddy
      #   DRCI.reachable_feed_item?(snapshot['40236440']) #=> false
      # @example Thread in sewing needles inside a worn carryall
      #   DRCI.reachable_feed_item?(snapshot['40235914']) #=> true
      def reachable_feed_item?(item, crafting_bag: crafting_bag_id)
        bag = item.parent_item
        return false unless item.relation == 'in' && !bag.nil?

        reachable_feed_bags?(bag, crafting_bag) && !thrown_away?(item.id)
      end

      # The player's +crafting_container+ setting, memoized
      # ({Lich::Common::UserDefs}) so a caller that asks
      # {reachable_feed_item?} once per item of a listing doesn't re-read
      # every profile each time. Rebuilt after the player edits their
      # settings, the next time any script reads them, as
      # {Lich::DragonRealms::CustomSubstitutions} is; {reset!} (called at
      # login) also rebuilds it. Only the setup profile is read, as for
      # {prefer_room_trash?}.
      #
      # @api private
      module CraftingContainerSetting
        extend Lich::Common::UserDefs

        class << self
          # @return [Object, nil] the setting as written; nil when unset or
          #   when settings are unavailable (no dr-scripts, early boot, or a
          #   raising accessor)
          def value
            memoize(:crafting_container) { read }
          end

          private

          # @return [Integer, nil] see {Lich::Common::UserDefs#memo_stamp}
          def memo_stamp
            settings_generation
          end

          # @return [Object, nil]
          def read
            return nil unless defined?(get_settings)

            settings = get_settings
            settings.nil? ? nil : settings[:crafting_container]
          rescue StandardError
            nil
          end
        end
      end

      # The id of the crafting bag, the +crafting_container+ setting
      # ({CraftingContainerSetting}), when it names one worn item
      # ({worn_ref}), as {DRCC.crafting_trash_ref} tells it apart from a
      # worn trash can.
      #
      # @return [String, nil] the id, without "#"; nil when the setting is
      #   unset, names no single worn item, or settings are unavailable
      # @example crafting_container: wicker basket, one worn wicker basket 4242
      #   DRCI.crafting_bag_id #=> "4242"
      def crafting_bag_id
        bag = CraftingContainerSetting.value
        return nil if bag.nil? || bag.to_s.strip.empty?

        worn_ref(bag).to_s[ITEM_ID_REF_PATTERN, 1]
      end

      # Whether +bag+ and every container around it, up to the outermost one
      # (worn, held or on the ground), lets a get by id through: none is
      # closed, none has an +in_selector+ (reached another way, as an eddy is
      # through its portal), and none has a trash can's noun ({trash_storage},
      # the player's +custom_trash_storage+ included: a worn bucket lists
      # what was dropped in until it is flushed, and a pouch dropped in went
      # with whatever it holds). The crafting bag is not a trash can, whatever
      # its noun.
      #
      # A chain the feed doesn't finish counts as out of reach: a container
      # "in" or "on" another the listing doesn't hold (its parent is unknown,
      # so whether that is open is too), or a chain deeper than
      # {Lich::Common::Inventory::MAX_TREE_DEPTH}, which a +loc+ cycle always
      # is (the walk is bounded, so a cycle ends it too). An incomplete chain
      # excludes the item from the results. The caller decides whether to try
      # a TAP or a search by name.
      #
      # @param bag [Lich::Common::Inventory::Item] the item's own container
      # @param crafting_bag [String, nil] the crafting bag's id, without "#"
      # @return [Boolean]
      # @api private
      def reachable_feed_bags?(bag, crafting_bag)
        trash = trash_storage
        Lich::Common::Inventory::MAX_TREE_DEPTH.times do
          return false if bag.closed? || !bag.in_selector.nil?
          return false if bag.id.to_s != crafting_bag.to_s && trash.include?(bag.noun.to_s.downcase)

          outer = bag.parent_item
          return !%w[in on].include?(bag.relation) if outer.nil?

          bag = outer
        end
        false
      end
      private_class_method :reachable_feed_bags?

      # The items carried whose full name is exactly +full_name+
      # ({feed_full_name}) and that a get by id reaches
      # ({reachable_feed_item?}), in the feed's order. Built for stacks whose
      # name the game's adjective and noun matching can't reach: the shop's
      # "dried red flowers" answer to `tap my red flower` but not to `tap my
      # dried flower`, and "red flower" reaches the fresh "red flowers" too.
      #
      # @param full_name [String] e.g. "dried red flowers"; a leading article
      #   and the case are ignored
      # @param snapshot [Lich::Common::Inventory::Snapshot, nil] the listing
      #   to search; nil asks the feed for one ({Lich::Common::Inventory.refresh})
      # @return [Array<Lich::Common::Inventory::Item>, nil] nil when the feed
      #   gives no listing
      # @example
      #   DRCI.stacks_named('dried red flowers')&.map(&:id) #=> ["79829034"]
      def stacks_named(full_name, snapshot: nil)
        snapshot ||= Lich::Common::Inventory.refresh
        return nil unless snapshot

        wanted = full_name.to_s.sub(FEED_NAME_ARTICLE, '').strip.downcase
        crafting_bag = crafting_bag_id
        snapshot.all.select { |item| reachable_feed_item?(item, crafting_bag: crafting_bag) && feed_full_name(item) == wanted }
      end

      # The items carried that a name means, in hand or in a container a get
      # by id reaches ({reachable_feed_item?}), in the feed's order.
      # The name's last word is the item's noun (a trailing "s" aside) and each
      # other word is a word of the item's full name ({feed_full_name}): "coal
      # nugget" means "a massive coal nugget", "alcohol" means "some grain
      # alcohol". Stricter than the game's TAP, which takes the last word as
      # the start of a noun, so "water" would also mean a waterskin. One
      # listing answers any number of names, where {exists?} sends a TAP each.
      #
      # @param name [String] e.g. "coal nugget"; a leading article and the
      #   case are ignored
      # @param snapshot [Lich::Common::Inventory::Snapshot, nil] the listing
      #   to search; nil asks the feed for one ({Lich::Common::Inventory.refresh})
      # @return [Array<Lich::Common::Inventory::Item>, nil] nil when the feed
      #   gives no listing; empty for a blank name
      # @example
      #   DRCI.carried_named('coal nugget')&.map(&:id) #=> ["79862047"]
      def carried_named(name, snapshot: nil)
        snapshot ||= Lich::Common::Inventory.refresh
        return nil unless snapshot

        words = name.to_s.strip.sub(FEED_NAME_ARTICLE, '').downcase.split
        return [] if words.empty?

        noun = words.last.delete_suffix('s')
        crafting_bag = crafting_bag_id
        snapshot.all.select do |item|
          item.noun.to_s.downcase.delete_suffix('s') == noun && (words[0..-2] - feed_full_name(item).split).empty? &&
            (item.held? || reachable_feed_item?(item, crafting_bag: crafting_bag))
        end
      end

      # The pieces in one stack, by its id (`count #<id>`).
      #
      # @param id [String, Integer] the stack's id, with or without "#"
      # @return [Integer] the pieces; 1 for a one-piece stack; 0 when nothing
      #   has that id or the reply gives no count
      # @example
      #   DRCI.count_stack('79829034') #=> 25
      def count_stack(id)
        reply = DRC.bput("count ##{id.to_s.delete_prefix('#')}", *STACK_COUNT_REPLIES).to_s
        return 1 if reply.start_with?(STACK_ONE_PART)

        reply[STACK_COUNT_PATTERN, 1].to_i
      end

      # Disposes of an item already in hand. Never GETs: see {dispose_trash}.
      #
      # @return [Boolean] true if disposed, false if not
      # @api private
      #
      # A worn trash can with a verb is flushed with it ({flush_worn_trashcan}).
      # When a bucket doesn't flush, the item is taken back out
      # ({take_back_unflushed}), because a bucket throws an unflushed item out
      # onto the floor about five minutes later, wherever its wearer is by
      # then. The item then goes on to the room's trash and, failing that, is
      # dropped here, with a message saying so and why.
      #
      # With +room_first+ and a worn trash can, the room's trash is tried
      # first ({dispose_in_room_trash}), skipping receptacles that share the
      # worn trash can's noun; only when none takes the item does it go in
      # the worn trash can, and from there (unflushed) straight to the floor,
      # since the room's trash already said no.
      #
      # @param unflushed [Hash, nil] set once the worn trash can failed to
      #   flush: :trashcan (as configured), :noun (its GameObj noun, or nil)
      #   and :why (what the verb got). Room receptacles with that noun are
      #   skipped, since "put ... in bucket" could reach the worn bucket again.
      # @param room_first [Boolean] try the room's trash before the worn trash can
      # @param floor [Boolean] go straight to the floor: a DROP that asked to
      #   be sent again is retried as a DROP, without asking the room's trash
      #   (which already said no) a second time
      def dispose_held_trash(item, worn_trashcan = nil, worn_trashcan_verb = nil, retries:, unflushed: nil, room_first: false, floor: false)
        return false if dispose_retries_exhausted?(retries)
        return dispose_on_floor(item, retries, unflushed) if floor

        room_tried = false
        if worn_trashcan && room_first && unflushed.nil?
          # The worn list's noun when it has one; else the configured name's,
          # so an unlisted worn bucket still keeps "put ... in bucket" off it.
          avoid = { trashcan: worn_trashcan, noun: worn_trashcan_noun(worn_trashcan) || DRC.get_noun(worn_trashcan) }
          result = dispose_in_room_trash(item, retries, avoid: avoid, retry_args: [worn_trashcan, worn_trashcan_verb], room_first: true)
          return true if result == :success
          return result unless result == :failure

          room_tried = true
        end

        if worn_trashcan
          hands_before = dispose_item_hands(item).values
          result = execute_dispose_command("put #{item_ref(item)} in #{item_ref(worn_trashcan)}", item, retries, worn_trashcan, worn_trashcan_verb, room_first: room_first, missing: room_tried)
          if result == :success
            return true unless worn_trashcan_verb

            # The one that left the hands, when the noun is held twice.
            held = hands_before.find { |id, _name| id && !held_ids.include?(id) } || hands_before.first

            flush = flush_worn_trashcan(worn_trashcan, worn_trashcan_verb)
            return true if flush == :flushed || flush == :unconfirmed

            unflushed = { trashcan: worn_trashcan, noun: worn_trashcan_noun(worn_trashcan), why: flush, name: (held&.last || item).to_s.sub(/\A(?:an?|some|the) /i, '') }
            taken = take_back_unflushed(item, held, unflushed)
            return true unless taken

            item = taken
          elsif result == :missing
            # The game has no worn trash can by that name, so the room
            # receptacles skipped for sharing its noun can't reach one. Ask
            # those, and only those: the rest already said no. With no noun
            # (a trash can named by id), none were skipped.
            if avoid[:noun]
              result = dispose_in_room_trash(item, retries, only: avoid[:noun], retry_args: [worn_trashcan, worn_trashcan_verb], room_first: true)
              return true if result == :success
              return result unless result == :failure
            end
          else
            return result unless result == :failure
          end
        end

        unless room_tried
          result = dispose_in_room_trash(item, retries, avoid: unflushed, unflushed: unflushed)
          return true if result == :success
          return result unless result == :failure
        end

        dispose_on_floor(item, retries, unflushed)
      end

      # No trash bins, or none took the item: drops it here. A DROP the game
      # asks to have sent again is retried as a DROP ({dispose_held_trash}
      # with +floor+).
      #
      # @return [Boolean] true if dropped, false if not
      # @api private
      def dispose_on_floor(item, retries, unflushed)
        announce_unflushed_drop(unflushed) if unflushed
        result = execute_dispose_command("drop #{item_ref(item)}", item, retries, unflushed: unflushed, floor: true)
        case result
        when :success
          true
        when :failure
          Lich::Messaging.msg("bold", "DRCI: Failed to dispose of '#{item}'.")
          false
        else
          result
        end
      end

      # Tries the room's trash: the room's meta:trashcan tag, then room
      # objects whose noun is a recognized receptacle ({trash_storage}).
      # Sends nothing when the room has none.
      #
      # @param item [String] the item, in hand
      # @param retries [Integer] remaining retry attempts
      # @param avoid [Hash, nil] :trashcan and :noun of a worn trash can whose
      #   noun the room receptacle must not share ({unflushed_receptacle?});
      #   :why when it just failed to flush
      # @param unflushed [Hash, nil] passed on to a retry
      # @param retry_args [Array] worn trash can and verb for a retry
      # @param room_first [Boolean] passed on to a retry
      # @param only [String, nil] a noun: when given, only receptacles with
      #   it are tried (the ones skipped before for sharing the worn trash
      #   can's noun), and +avoid+ is not used
      # @return [Symbol, Boolean] :success, :failure (no room trash took it),
      #   or a final boolean for dispose_trash to return
      # @api private
      def dispose_in_room_trash(item, retries, avoid: nil, unflushed: nil, retry_args: [], room_first: false, only: nil)
        # Check for meta:trashcan tag on the room to identify a specific trashcan to use.
        metatag_match = Room.current&.tags.to_a.find { |t| t =~ /meta:trashcan:(?<trashcan>.*)/ }&.match(/meta:trashcan:(?<trashcan>.*)/)
        if metatag_match
          metatag_trashcan = metatag_match[:trashcan]

          # Gelapod needs special handling since you feed it, and it disappears in winter
          metatag_trash_command = nil
          if metatag_trashcan == 'gelapod'
            metatag_trash_command = "feed #{item_ref(item)} to gelapod" if DRRoom.room_objs.include?('gelapod')
          else
            metatag_trash_command = "put #{item_ref(item)} in #{metatag_trashcan}"
          end

          metatag_trash_command = nil if room_receptacle_skipped?(metatag_trashcan.split, avoid, only)

          # gelapod is not here - probably winter move on to next attempt to get rid of
          unless metatag_trash_command.nil?
            result = execute_dispose_command(metatag_trash_command, item, retries, *retry_args, unflushed: unflushed, room_first: room_first)
            return :success if result == :success
            return result unless result == :failure
          end
        end

        recognized_trash = trash_storage
        trashcans = DRRoom.room_objs
                          .reject { |obj| obj =~ /azure \w+ tree/ }
                          .map { |long_name| DRC.get_noun(long_name) }
                          .select { |obj| recognized_trash.include?(obj) }

        trashcans.each do |trashcan|
          if trashcan == 'gloop'
            trashcan = 'bucket' if DRRoom.room_objs.include?('bucket of viscous gloop')
            trashcan = 'cauldron' if DRRoom.room_objs.include?('small bubbling cauldron of viscous gloop')
          elsif trashcan == 'bucket'
            trashcan = 'sturdy bucket' if DRRoom.room_objs.include?('sturdy bucket')
          elsif trashcan == 'basket'
            trashcan = 'waste basket' if DRRoom.room_objs.include?('waste basket')
          elsif trashcan == 'bin'
            trashcan = 'waste bin' if DRRoom.room_objs.include?('waste bin')
            trashcan = 'small bin' if DRRoom.room_objs.include?('small bin concealed with some nearby brush')
          elsif trashcan == 'arms'
            trashcan = 'statue'
          elsif trashcan == 'birdbath'
            trashcan = 'alabaster birdbath'
          elsif trashcan == 'turtle'
            trashcan = 'stone turtle'
          elsif trashcan == 'tree'
            trashcan = 'hollow' if DRRoom.room_objs.include?('dead tree with a darkened hollow near its base')
          elsif trashcan == 'basin'
            trashcan = 'stone basin' if DRRoom.room_objs.include?('hollow stone basin')
          elsif trashcan == 'tangle'
            trashcan = 'dark gap' if DRRoom.room_objs.include?('tangle of thick roots forming a dark gap')
          elsif XMLData.room_title == '[[A Junk Yard]]'
            trashcan = 'bin'
          elsif trashcan == 'gelapod'
            trash_command = "feed #{item_ref(item)} to gelapod"
          end

          trash_command = "put #{item_ref(item)} in #{trashcan}" unless trashcan == 'gelapod'
          # After the mapping above: "bucket of viscous gloop" is put in as "bucket".
          next if room_receptacle_skipped?(trashcan.split, avoid, only)

          result = execute_dispose_command(trash_command, item, retries, *retry_args, unflushed: unflushed, room_first: room_first)
          return :success if result == :success
          return result unless result == :failure
        end

        :failure
      end

      # @return [Boolean] true (after saying so) when no retries remain
      # @api private
      def dispose_retries_exhausted?(retries)
        return false if retries.positive?

        Lich::Messaging.msg("bold", "DRCI: dispose_trash exceeded max retries")
        true
      end

      # Whether the character opted in to room trash before the worn trash
      # can: the +prefer_room_trash: true+ setting. Read on each call, so a
      # settings change applies at once; false when settings are unavailable
      # (no dr-scripts, early boot, or a raising accessor).
      #
      # Only the setup profile is read: +get_settings+ with no suffixes loads
      # Char-setup.yaml and its includes. A flex profile a script loads with
      # +get_settings(args.flex)+ (Char-hunt.yaml for combat-trainer, say) is
      # not, so the setting there has no effect. Set it in Char-setup.yaml
      # or an include.
      #
      # @return [Boolean]
      #
      # @example In Char-setup.yaml (or an include)
      #   prefer_room_trash: true
      def prefer_room_trash?
        return false unless defined?(get_settings)

        settings = get_settings
        !settings.nil? && settings[:prefer_room_trash] == true
      rescue StandardError
        false
      end

      # Executes a dispose command and handles common retry/recovery patterns.
      #
      # The item is in hand when this runs, and it never GETs the item again:
      # see {dispose_trash}.
      #
      # @param command [String] game command to execute
      # @param item [String] item being disposed
      # @param retries [Integer] remaining retry attempts
      # @param retry_args [Array] extra args to pass to dispose_held_trash on retry
      # @param unflushed [Hash, nil] passed to dispose_held_trash on retry
      # @param room_first [Boolean] passed to dispose_held_trash on retry
      # @param missing [Boolean] return :missing, not :failure, when the game
      #   finds no target by that name and the item is still in hand
      # @param floor [Boolean] passed to dispose_held_trash on retry
      # @return [Symbol, Boolean] :success, :failure (try the next way),
      #   :missing (with +missing+), or a final boolean for dispose_trash to
      #   return
      #
      # @api private
      def execute_dispose_command(command, item, retries, *retry_args, unflushed: nil, room_first: false, missing: false, floor: false)
        hands_before = dispose_item_hands(item)
        reply = DRC.bput(command, DROP_TRASH_SUCCESS_PATTERNS, DROP_TRASH_FAILURE_PATTERNS, DROP_TRASH_RETRY_PATTERNS, /^Perhaps you should be holding that first/, /^But you aren't holding that/)
        case reply
        when *DROP_TRASH_SUCCESS_PATTERNS
          :success
        when /^Perhaps you should be holding that first/, /^But you aren't holding that/
          in_hands?(item) ? :failure : dispose_item_not_held(item)
        when *DROP_TRASH_FAILURE_PATTERNS
          missing && reply.match?(DISPOSE_TARGET_NOT_FOUND) && in_hands?(item) ? :missing : :failure
        when *DROP_TRASH_RETRY_PATTERNS
          return dispose_item_not_held(item) unless in_hands?(item)

          dispose_held_trash(item, *retry_args, retries: retries - 1, unflushed: unflushed, room_first: room_first, floor: floor)
        else
          # No reply matched before bput's timeout. If a hand that held the
          # item now holds something else, count it as disposed. That only
          # says the item left the hand, for any reason (the command took
          # effect, or it decayed, was stolen or dissipated), not that it
          # reached the receptacle. Either way it is gone, and getting
          # another to dispose of is the one thing to avoid.
          return :failure if hands_before.all? { |hand, held| dispose_hand_state(hand) == held }

          Lich::Messaging.msg("bold", "DRCI: No reply to '#{command}', but '#{item}' has left your hands; treating it as disposed.")
          :success
        end
      end

      # Uses a worn trash can's verb to flush it, a pair at a time, up to
      # {WORN_TRASHCAN_FLUSH_ROUNDS} pairs. A bucket confirms the flush
      # ({WORN_TRASHCAN_FLUSHED}); the drum line before it is not waited for,
      # so bput reads on to the line that says what happened. A trash can
      # whose replies are {WORN_TRASHCAN_UNCONFIRMED} gets its verb twice and
      # counts as emptied, as before.
      #
      # For a script that puts items in the worn trash can by itself (e.g.
      # several, then one flush) instead of through {dispose_trash}. Anything
      # but :flushed or :unconfirmed means the items are still in it; a bucket
      # throws them out onto the floor about five minutes later, wherever its
      # wearer is by then.
      #
      # @param worn_trashcan [String] the worn trash can
      # @param verb [String] its verb, e.g. "tap"
      # @return [Symbol, String] :flushed, :unconfirmed, or what the last use
      #   of the verb got, for the message: the reply, or "no reply"
      #
      # @example
      #   DRCI.flush_worn_trashcan('bucket', 'tap') #=> :flushed
      def flush_worn_trashcan(worn_trashcan, verb)
        command = "#{verb} #{item_ref(worn_trashcan)}"
        no_effect = /^You #{Regexp.escape(verb)} .+ that you are wearing\./i
        last = nil
        WORN_TRASHCAN_FLUSH_ROUNDS.times do
          2.times do |use|
            reply = DRC.bput(command, WORN_TRASHCAN_FLUSHED, WORN_TRASHCAN_TAP_AGAIN, no_effect, *WORN_TRASHCAN_UNCONFIRMED)
            return :flushed if reply.match?(WORN_TRASHCAN_FLUSHED)

            if WORN_TRASHCAN_UNCONFIRMED.any? { |pattern| reply.match?(pattern) }
              DRC.bput(command, *WORN_TRASHCAN_UNCONFIRMED) if use.zero?
              return :unconfirmed
            end

            last = reply.empty? ? 'no reply' : reply
            break unless reply.match?(WORN_TRASHCAN_TAP_AGAIN)
          end
        end
        last
      end

      # The GameObj noun of the worn trash can, when exactly one worn item is
      # it ({carried_ids}); nil otherwise.
      #
      # @param worn_trashcan [String]
      # @return [String, nil]
      # @api private
      def worn_trashcan_noun(worn_trashcan)
        ids = carried_ids(GameObj.inv, worn_trashcan)
        return nil unless ids.size == 1

        noun = GameObj.inv.find { |obj| held_obj_id(obj) == ids.first }&.noun.to_s
        noun.empty? ? nil : noun
      end

      # Takes an item a worn trash can didn't flush back out of it: by its id
      # when the hands gave one before the put, otherwise by name from the
      # trash can. Says what happened.
      #
      # @param item [String] the item as dispose_trash was given it
      # @param held [Array, nil] [id, name] of the item before the put
      # @param unflushed [Hash] see {dispose_held_trash}
      # @return [String, nil] how to name the item now in hand, or nil when
      #   it is gone (flushed after all) or could not be taken back
      # @api private
      def take_back_unflushed(item, held, unflushed)
        trashcan = unflushed[:trashcan]
        id = item.to_s[ITEM_ID_REF_PATTERN, 1] || held&.first
        ref = id ? "##{id}" : nil
        command = ref ? "get #{ref}" : "get #{item_ref(item)} from #{item_ref(trashcan)}"
        name = unflushed[:name]
        reply = DRC.bput(command, /^You get/, /^You pick up/, /^What were you referring to/, /^I could not find/, /free hand/)
        if reply.match?(/^What were you referring to|^I could not find/)
          Lich::Messaging.msg("bold", "DRCI: Your #{trashcan} did not confirm a flush (#{unflushed[:why]}), but the #{name} is no longer there; treating it as disposed.")
          return nil
        end
        if reply.match?(/^You get|^You pick up/) && in_hands?(ref || item)
          Lich::Messaging.msg("bold", "DRCI: Your #{trashcan} did not flush (#{unflushed[:why]}). Left there, the #{name} would be thrown out onto the floor in about 5 minutes, wherever you are by then. Took it back out to dispose of here instead.")
          return ref || item
        end

        Lich::Messaging.msg("bold", "DRCI: Your #{trashcan} did not flush (#{unflushed[:why]}), and the #{name} could not be taken back out ('#{command}': #{reply.empty? ? 'no reply' : reply}). It will be thrown out onto the floor in about 5 minutes, wherever you are by then.")
        nil
      end

      # Whether {dispose_in_room_trash} skips a room receptacle named by
      # +words+: with +only+, every receptacle without that noun; otherwise
      # the ones {unflushed_receptacle?} keeps off the worn trash can.
      #
      # @return [Boolean]
      # @api private
      def room_receptacle_skipped?(words, avoid, only)
        return words.none? { |word| word.casecmp?(only) } if only

        unflushed_receptacle?(words, avoid)
      end

      # Whether a room receptacle named by +words+ must be skipped because it
      # shares the worn trash can's noun: an untargeted "put ... in bucket"
      # could reach the worn bucket. Says so (once per receptacle) only when
      # the worn trash can just failed to flush (+:why+); before the worn
      # trash can is tried (room first), the item simply goes on to it.
      #
      # @param words [Array<String>] the receptacle's name, as words
      # @param unflushed [Hash, nil] see {dispose_held_trash}
      # @return [Boolean]
      # @api private
      def unflushed_receptacle?(words, unflushed)
        return false unless unflushed && unflushed[:noun]
        return false unless words.map(&:downcase).include?(unflushed[:noun].downcase)
        return true unless unflushed[:why]

        name = words.join(' ')
        skipped = (unflushed[:skipped] ||= [])
        unless skipped.include?(name)
          skipped << name
          Lich::Messaging.msg("bold", "DRCI: Not using the room's #{name}: 'put ... in #{words.last}' could reach your #{unflushed[:trashcan]} again.")
        end
        true
      end

      # Says, before the drop, that an item a worn trash can didn't flush is
      # being dropped on the floor here, and why. Once per item: a drop
      # retried after a warning comes back through here.
      #
      # @param unflushed [Hash] see {dispose_held_trash}
      # @return [void]
      # @api private
      def announce_unflushed_drop(unflushed)
        return if unflushed[:announced]

        unflushed[:announced] = true
        room = XMLData.room_title.to_s.gsub(/\A\[+|\]+\z/, '')
        Lich::Messaging.msg("bold", "DRCI: Dropping the #{unflushed[:name]} on the floor here (#{room}): your #{unflushed[:trashcan]} did not flush (#{unflushed[:why]}) and no trash in this room took it. Otherwise the #{unflushed[:trashcan]} would throw it out in about 5 minutes, wherever you are by then.")
      end

      # The hands holding the item, each with what it holds (id and name).
      #
      # @return [Hash{String => Array}] hand => [id, name]
      # @api private
      def dispose_item_hands(item)
        %w[left right].select { |hand| in_hand?(item, hand) }.to_h { |hand| [hand, dispose_hand_state(hand)] }
      end

      # @return [Array] [id, name] of what the hand holds
      # @api private
      def dispose_hand_state(hand)
        obj = hand == 'left' ? GameObj.left_hand : GameObj.right_hand
        [obj&.id, obj&.name]
      end

      # @return [false]
      # @api private
      def dispose_item_not_held(item)
        Lich::Messaging.msg("bold", "DRCI: '#{item}' is no longer in your hands (it may already have been disposed of). Not getting another to dispose of.")
        false
      end

      #########################################
      # SEARCH FOR ITEM
      #########################################

      # Searches inventory for an item using the INV SEARCH command.
      #
      # @param item [String] item noun to search for
      # @return [Boolean] true if item is found in inventory
      #
      # @example
      #   DRCI.search?("deed")  #=> true if found
      def search?(item)
        !!(DRC.bput("inv search #{item}", /^You can't seem to find anything/, /(?:An?|Some) .+ is (?:in|being)/) =~ /(?:An?|Some) .+ is (?:in|being)/)
      end

      # Checks if an item is currently worn.
      #
      # Answers true from the worn-items list ({GameObj.inv}) without sending
      # anything when a worn item's name has the name's words (see
      # {.carried_name_pattern}). DR re-sends that list with every hand change,
      # ahead of the reply text, so it is current. Otherwise, and for a name
      # starting with an ordinal ("second") or "other", the item is tapped and
      # the reply decides, as before. Answering from the list means another
      # script tapping at the same moment can't hand this one its reply.
      #
      # @param item [String] item noun to check
      # @return [Boolean] true if item is currently worn
      #
      # @example Wearing "some polished thin-edged zills with silvered esoteric filigree"
      #   DRCI.wearing?('zills')            #=> true, nothing sent
      #   DRCI.wearing?('thin-edged zills') #=> true, nothing sent
      #   DRCI.wearing?('zill')             #=> taps "my zill"
      def wearing?(item)
        return true if item.is_a?(String) && !ordinal_name?(item) && carried_ids(GameObj.inv, item).any?

        !!(tap(item) =~ /wearing/)
      end

      # Checks if an item is inside a container by tapping it.
      #
      # @param item [String] item noun to check
      # @param container [String, nil] container noun to check, or nil for any
      # @return [Boolean] true if item is inside a container
      def inside?(item, container = nil)
        !!(tap(item, container) =~ /inside/)
      end

      # Checks if an item exists in inventory or a container.
      #
      # With no container, answers true without sending anything when a worn
      # item ({GameObj.inv}) or a held item has the name's words (see
      # {.carried_name_pattern}). DR does not promise which item TAP finds as
      # the "second", so a name starting with an ordinal asks for at least that
      # many: "second pack" answers true when two worn or held items match.
      # Anything else (a container, too few matches, a name starting with
      # "other", an item that isn't a String) is tapped and the reply decides,
      # as before: a miss in the worn list and the hands proves nothing, the
      # item may be stowed.
      #
      # @param item [String] item noun to check
      # @param container [String, nil] container to check in, or nil for general inventory
      # @return [Boolean] true if the item exists
      #
      # @example
      #   DRCI.exists?("deed")
      #   DRCI.exists?("sword", "backpack")
      def exists?(item, container = nil)
        return true if container.nil? && carried_at_least?(item)

        case tap(item, container)
        when *TAP_SUCCESS_PATTERNS
          true
        else
          false
        end
      end

      # Taps an item and returns the game response string.
      #
      # The tap response indicates whether the item is worn, inside a
      # container, etc. Used by {.wearing?}, {.inside?}, and {.exists?}.
      #
      # @param item [String] item noun to tap
      # @param container [String, nil] container to qualify the tap, or nil for general inventory
      # @return [String, nil] game response text, or nil if item is nil
      def tap(item, container = nil)
        return nil unless item

        from = container
        from = "from #{item_ref(container)}" if container && !(container =~ /^(in|on|under|behind|from) /i)
        DRC.bput("tap #{item_ref(item)} #{from}", *TAP_SUCCESS_PATTERNS, *TAP_FAILURE_PATTERNS)
      end

      # Checks if the item is in either hand.
      #
      # @param item [String, DRC::Item] item noun or Item object
      # @return [Boolean] true if item is in either hand
      #
      # @see .in_hand?
      def in_hands?(item)
        in_hand?(item, 'either')
      end

      # Checks if the item is in the left hand.
      #
      # @param item [String, DRC::Item] item noun or Item object
      # @return [Boolean] true if item is in the left hand
      #
      # @see .in_hand?
      def in_left_hand?(item)
        in_hand?(item, 'left')
      end

      # Checks if the item is in the right hand.
      #
      # @param item [String, DRC::Item] item noun or Item object
      # @return [Boolean] true if item is in the right hand
      #
      # @see .in_hand?
      def in_right_hand?(item)
        in_hand?(item, 'right')
      end

      # The hand that holds an item: "left", "right", or nil when neither
      # does. Reads the hands only; sends no game command.
      #
      # A hand holds the item when {.in_hand?} says so. That check matches the
      # name's first and last words as word starts, in order
      # ({DRC::Item.from_text}), anywhere in the hand's name, so a bare
      # "crossbow" is in both hands when one holds "crossbow bolts". When both
      # hands match, the hand whose item the name means by the {.held_id} rule
      # (the GameObj noun) holds it. When that rule can't pick exactly one
      # hand (two crossbows, say), or both hands show the same name (a caller
      # passing {DRC.left_hand} to mean that hand), +prefer+ does.
      #
      # @param item [String, DRC::Item] item noun, "#<id>", or Item object
      # @param prefer [String] "left" or "right", the hand returned when both
      #   hands match and neither the shown names nor the nouns tell them apart
      # @return [String, nil] "left", "right", or nil if neither hand holds it
      # @raise [ArgumentError] if +prefer+ is not "left" or "right"
      #
      # @example "crossbow bolts" in the left hand, "battle crossbow" in the right
      #   DRCI.held_hand('crossbow') #=> "right"
      #   DRCI.in_left_hand?('crossbow') #=> true
      #
      # @see .in_hand?
      # @see .held_id
      def held_hand(item, prefer: 'left')
        raise ArgumentError, "prefer must be 'left' or 'right', not #{prefer.inspect}" unless %w[left right].include?(prefer)

        left = in_left_hand?(item)
        right = in_right_hand?(item)
        return left ? 'left' : ('right' if right) unless left && right
        return prefer if DRC.left_hand.to_s.casecmp?(DRC.right_hand.to_s)

        phrase = item.is_a?(DRC::Item) ? item.short_name : item
        # short_name joins an adjective with a dot ("battle.crossbow"); the
        # held_id rule takes words. A nameless Item gives "", which matches
        # no held item.
        id = held_id(phrase.to_s.tr('.', ' '))
        return prefer unless id

        id_in_hand?(id, 'right') ? 'right' : 'left'
      end

      # Checks if an item is in one or more hands.
      #
      # Accepts a string noun, a +"#<id>"+ reference, or a {DRC::Item}
      # object. Strings are converted to Item objects for regex matching
      # against hand contents; a +"#<id>"+ reference has no noun to match, so
      # it is compared with the GameObj hand ids instead (exact item only).
      #
      # @param item [String, DRC::Item] item noun, "#<id>", or Item object
      # @param which_hand [String] "left", "right", "either", or "both"
      # @return [Boolean] true if item is in the specified hand(s)
      #
      # @example Check either hand
      #   DRCI.in_hand?("sword")
      #
      # @example Check specific hand
      #   DRCI.in_hand?("shield", "left")
      #
      # @example Check for one exact item by id
      #   DRCI.in_hand?("#41234567")
      def in_hand?(item, which_hand = 'either')
        return false unless item

        if item.is_a?(String) && (id = item[ITEM_ID_REF_PATTERN, 1])
          return id_in_hand?(id, which_hand)
        end

        item = DRC::Item.from_text(item) if item.is_a?(String)
        case which_hand.downcase
        when 'left'
          !!(DRC.left_hand =~ item.short_regex)
        when 'right'
          !!(DRC.right_hand =~ item.short_regex)
        when 'either'
          in_left_hand?(item) || in_right_hand?(item)
        when 'both'
          in_left_hand?(item) && in_right_hand?(item)
        else
          Lich::Messaging.msg("bold", "DRCI: Unknown hand: #{which_hand}. Valid options are: left, right, either, both")
          false
        end
      end

      # Whether the item with this GameObj id is in the given hand(s). An empty
      # hand is a placeholder with a nil id, so it never matches.
      #
      # @param id [String] item id, without the leading "#"
      # @param which_hand [String] "left", "right", "either", or "both"
      # @return [Boolean]
      # @api private
      def id_in_hand?(id, which_hand)
        left = GameObj.left_hand&.id.to_s == id
        right = GameObj.right_hand&.id.to_s == id
        case which_hand.downcase
        when 'left' then left
        when 'right' then right
        when 'either' then left || right
        when 'both' then left && right
        else
          Lich::Messaging.msg("bold", "DRCI: Unknown hand: #{which_hand}. Valid options are: left, right, either, both")
          false
        end
      end

      # How long {.id_into_hand} waits between looks at the hands, in seconds.
      ID_INTO_HAND_POLL_INTERVAL = 0.1

      # Words that, like the ordinals in +$ORDINALS+ ("second"), make a name
      # pick one of several items by the game's own ordering. A name starting
      # with one is never resolved to an id (see {.held_obj_matches?}).
      HELD_REF_ORDINAL_WORDS = ['other'].freeze

      # The ids of the items in hand, right hand first. An empty hand (the
      # GameObj placeholder named "Empty", whose id is nil) is skipped. Reads
      # the GameObj hands only; sends no game command.
      #
      # @return [Array<String>] zero, one or two ids, without the leading "#"
      #
      # @example Right hand holds 41234567, left hand empty
      #   DRCI.held_ids #=> ["41234567"]
      def held_ids
        [GameObj.right_hand, GameObj.left_hand].filter_map { |obj| held_obj_id(obj) }.uniq
      end

      # The id of the one held item a name means. Reads the GameObj hands
      # only; sends no game command, so it is safe in roundtime.
      #
      # A name matches a held item when, after a leading "my " is dropped, its
      # noun ({DRC.get_noun}, which strips flavor text such as "with a
      # leather-wrapped hilt" before taking the noun) equals the item's noun,
      # ignoring case (so "leather" is not "leathers"), and each other word
      # before that flavor text is a word of the item's name. So the
      # shortened {DRC.right_hand} name "heavy bag" matches "heavy silk duffel
      # bag", and "skinning knife with a leather-wrapped hilt" matches a held
      # knife whose hand tag says "skinning knife": the description is not
      # compared, as hand tags don't carry it. "small steel skinning knife"
      # does not match that knife ("small" and "steel" aren't in its name),
      # and "leather pouch" never matches a held "weapon harness". A name
      # starting with an ordinal or "other" never matches.
      #
      # @param name [String, Integer, nil] noun phrase, or "#<id>"; an Integer
      #   is an id, as "#<id>"; nil matches any held item (so it gives nil when
      #   both hands hold something)
      # @param except [String, Integer, Array<String, Integer>] ids never
      #   returned (e.g. a sack being held)
      # @return [String, nil] the id, without "#"; nil when no held item
      #   matches or when two different held items match. For "#<id>", the id
      #   when that item is in either hand, else nil.
      #
      # @example Left hand "rat-pelt leather" 63721991, worn "sinuous leathers"
      #   DRCI.held_id('leather') #=> "63721991"
      #
      # @example Both hands hold leather
      #   DRCI.held_id('leather') #=> nil
      #
      # @example Right hand "skinning knife" 306618 (a long name's flavor text is dropped)
      #   DRCI.held_id('skinning knife with a leather-wrapped hilt') #=> "306618"
      def held_id(name = nil, except: [])
        ids = matching_held_ids(held_except(except), name)
        ids.size == 1 ? ids.first : nil
      end

      # Runs a block that should put an item in hand, and returns the id of the
      # item it put there. The hands are read before the block; the id must be
      # one not held then. Sends no game command itself, only the block does.
      #
      # On DR the hand tag arrives before the reply text, so a bput-based block
      # resolves at the first look; an fput-based one may need the poll.
      #
      # @param name [String, Integer, nil] when given, the new item must match
      #   it as in {.held_id}; nil means any new item
      # @param except [String, Integer, Array<String, Integer>] ids never returned
      # @param timeout [Numeric] seconds to keep looking after a truthy block,
      #   every {ID_INTO_HAND_POLL_INTERVAL}; 0 looks once
      # @yieldreturn [Object] truthy if the command worked
      # @return [String, nil] the new id, without "#"; nil when the block was
      #   falsy (no looking), nothing new and matching arrived in time, or two
      #   new items matched
      # @raise [ArgumentError] without a block, or for a non-finite timeout
      #   (Float::INFINITY, NaN); raised before the block runs
      #
      # @example Id of the leather just bought
      #   DRCI.id_into_hand(name: 'leather') { DRCT.order_item(room, 3) == 'takes some coins from you' }
      def id_into_hand(name: nil, except: [], timeout: 1)
        raise ArgumentError, 'DRCI.id_into_hand needs a block' unless block_given?

        seconds = timeout.to_f
        raise ArgumentError, "DRCI.id_into_hand needs a finite timeout, got #{timeout.inspect}" unless seconds.finite?

        looks = [(seconds / ID_INTO_HAND_POLL_INTERVAL).ceil, 0].max
        skip = held_ids + held_except(except)
        return nil unless yield

        found = matching_held_ids(skip, name)
        looks.times do
          break unless found.empty?

          sleep ID_INTO_HAND_POLL_INTERVAL
          found = matching_held_ids(skip, name)
        end
        found.size == 1 ? found.first : nil
      end

      # A reference to a worn container for a command: its "#<id>" when
      # exactly one worn item (GameObj.inv) matches the given name, so a held
      # or stowed item of the same noun can't be picked instead. Sends no game
      # command.
      #
      # A worn item matches by the rule {.wearing?} and {.exists?} use (see
      # {.carried_ids}): the name's words are whole words of the item's name,
      # in order, and one of them is the item's own noun. That holds for the
      # long names in the worn-items list, so "zills" and "thin-edged zills"
      # give the id of "some polished thin-edged zills with silvered esoteric
      # filigree". "leather pouch" is not the "weapon harness with a leather
      # pouch" (noun harness), and "pelt pack" is not the "rat-pelt pack".
      #
      # Not for DRCC crafting methods on Lich versions that prepend "my " to
      # the container (that gives "my #123").
      #
      # @param name [String, Integer, nil] container name, e.g. "duffel bag";
      #   surrounding whitespace is dropped. An Integer is an id, given back
      #   as "#<id>".
      # @return [String, nil] "#<id>" for one match; {.item_ref}(name) ("my
      #   duffel bag") for zero or several matches, no worn list, or a name
      #   starting with an ordinal or "other"; "#..." and "my ..." unchanged;
      #   nil for nil
      #
      # @example One worn duffel bag 758573
      #   DRCI.worn_ref('duffel bag') #=> "#758573"
      def worn_ref(name)
        return nil if name.nil?

        name = name.is_a?(Integer) ? "##{name}" : name.to_s.strip
        return name if name =~ /\A(my |#)/i

        words = name.downcase.split
        inv = GameObj.inv
        return item_ref(name) if words.empty? || held_ref_ordinal?(words.first) || inv.nil?

        ids = carried_ids(inv, name)
        ids.size == 1 ? "##{ids.first}" : item_ref(name)
      end

      # The id of the one item directly in a container that a name means,
      # read from an Inventory feed snapshot ({Lich::Common::Inventory}). Uses
      # the {.held_id} rule (noun equal to the name's {DRC.get_noun} noun,
      # ignoring case; each other word before any flavor text a word of the
      # item's name; a leading "my " dropped; an ordinal or "other" first
      # word never matches). Sends no game command and reads only the
      # snapshot given, so the answer is as old as that snapshot: the caller
      # must expect the id to name nothing any more, or a different item.
      #
      # @param name [String, Integer, nil] noun phrase, e.g. "pins" or
      #   "sepia pins"; an Integer is an id, as in {.held_id}
      # @param container [String, Integer, nil] the container's id, with or
      #   without "#" (an Integer is an id); anything else gives nil
      # @param snapshot [Lich::Common::Inventory::Snapshot, nil] the feed
      #   snapshot to read; nil gives nil
      # @return [String, nil] the id, without "#"; nil when the snapshot, the
      #   container or a matching item is missing, when two different items
      #   in it match, or when the container is locked (contents unknown)
      #
      # @example Some sepia pins 4101800 in the worn duffel bag 2391122
      #   DRCI.stored_id('pins', '#2391122', snapshot: Lich::Common::Inventory.current) #=> "4101800"
      def stored_id(name, container, snapshot:)
        ids = stored_ids(name, container, snapshot: snapshot)
        ids.size == 1 ? ids.first : nil
      end

      # The ids of every item directly in a container that a name means, read
      # from an Inventory feed snapshot, by the same rule as {.stored_id} (the
      # {.held_id} rule: the name's noun is {DRC.get_noun}'s, so "skinning
      # knife with a leather-wrapped hilt" means a knife, never a hilt).
      # For a caller that must tell "one match" from "several" itself, e.g.
      # to drop an id it already holds while the snapshot shows the game a
      # choice. Sends no game command; as old as the snapshot given.
      #
      # @param name [String, Integer, nil] noun phrase; an Integer is an id
      # @param container [String, Integer, nil] the container's id, with or
      #   without "#" (an Integer is an id); anything else gives []
      # @param snapshot [Lich::Common::Inventory::Snapshot, nil] the feed
      #   snapshot to read; nil gives []
      # @return [Array<String>] the ids, without "#", in snapshot order; []
      #   when the snapshot, the container or a matching item is missing, or
      #   when the container is locked (contents unknown)
      #
      # @example Two pins in the worn duffel bag 2391122
      #   DRCI.stored_ids('pins', 2391122, snapshot: Lich::Common::Inventory.current) #=> ["4101800", "4101802"]
      #
      # @example A small steel skinning knife 4101860 in the same bag
      #   DRCI.stored_ids('skinning knife with a leather-wrapped hilt', 2391122, snapshot: Lich::Common::Inventory.current) #=> ["4101860"]
      def stored_ids(name, container, snapshot:)
        return [] if snapshot.nil? || name.nil?

        container_id = container.to_s.strip.delete_prefix('#')
        return [] unless container_id.match?(/\A\d+\z/)

        bag = snapshot[container_id]
        return [] unless bag

        bag.contents(:in).select { |item| held_obj_matches?(item, name) }.filter_map { |item| held_obj_id(item) }.uniq
      end

      # Whether a name means an item, by the {.held_id} rule (noun equal to
      # the name's {DRC.get_noun} noun, ignoring case; each other word before
      # any flavor text a word of the item's name; a leading "my " dropped;
      # an ordinal or "other" first word never matches; a lone "#<id>"
      # matches that id only). For items
      # that are no longer at hand, such as the ones {DRCC} remembers, so
      # every caller asks the same question {.held_id} asks of the hands.
      # Sends no game command.
      #
      # @param item [#id, #noun, #name] a GameObj, or anything with the same
      #   readers
      # @param name [String, Integer, nil] noun phrase, or "#<id>"; an
      #   Integer is an id
      # @return [Boolean]
      #
      # @example The shortened hand name of some sepia pins
      #   DRCI.item_named?(GameObj.right_hand, 'pins')       #=> true
      #   DRCI.item_named?(GameObj.right_hand, 'iron pins')  #=> false
      #
      # @example A held knife whose hand tag says "skinning knife"
      #   DRCI.item_named?(GameObj.right_hand, 'skinning knife with a leather-wrapped hilt') #=> true
      def item_named?(item, name)
        !item.nil? && !name.nil? && held_obj_matches?(item, name)
      end

      # Whether a name means this held GameObj (see {.held_id} for the rule).
      #
      # The name's noun is {DRC.get_noun}'s (its flavor text such as "with a
      # leather-wrapped hilt" stripped by {DRC.remove_flavor_text}, the
      # player's +custom_flavor_text_patterns+ included), and the words that
      # must be words of the item's name are the rest of that stripped
      # phrase. A noun get_noun can't find, or one that is not a whole word
      # of the stripped phrase, matches nothing.
      #
      # @param obj [GameObj] a hand object
      # @param name [String, Integer] noun phrase, optionally "my ..." or
      #   "#<id>"; an Integer is an id
      # @return [Boolean]
      # @api private
      def held_obj_matches?(obj, name)
        name = "##{name}" if name.is_a?(Integer)
        phrase = name.to_s.strip.sub(/\Amy\s+/i, '')
        words = phrase.downcase.split
        return false if words.empty? || held_ref_ordinal?(words.first)

        if (id = words.first[ITEM_ID_REF_PATTERN, 1]) && words.size == 1
          return held_obj_id(obj) == id
        end

        noun = DRC.get_noun(phrase).to_s.downcase
        return false if noun.empty? || !obj.noun.to_s.casecmp?(noun)

        others = DRC.remove_flavor_text(phrase).downcase.split
        noun_at = others.rindex(noun)
        return false unless noun_at

        others.delete_at(noun_at)
        name_words = obj.name.to_s.downcase.split
        others.all? { |word| name_words.include?(word) }
      end

      # The phrase half of how a name matches a worn or held item in
      # {.wearing?} and {.exists?} (the item's noun is the other half, see
      # {.carried_ids}): after a leading "my " and a leading article ("a",
      # "an", "some") are dropped, the name's words must appear in the item's
      # name in order, as whole words, ignoring case. A letter, digit, hyphen
      # or apostrophe next to them means they are part of a longer word.
      #
      # It works on both kinds of name DR gives an item: the long name in the
      # worn-items list ("some polished thin-edged zills with silvered esoteric
      # filigree") and the short name on a hand tag ("sanowret crystal"). So
      # "zills" and "thin-edged zills" match the zills, while "zill", "edged
      # zills" and "polished zills" don't, and "bag" doesn't match "bagpipes".
      #
      # @param name [String] a noun phrase
      # @return [Regexp, nil] nil for a name with no words
      # @api private
      def carried_name_pattern(name)
        words = name.to_s.strip.sub(/\Amy\s+/i, '').sub(/\A(?:a|an|some)\s+/i, '').split
        return nil if words.empty?

        /(?<![\w'-])#{words.map { |word| Regexp.escape(word) }.join('\s+')}(?![\w'-])/i
      end

      # The distinct ids of the items a name means among the given GameObjs; a
      # lone "#<id>" matches that id only. Otherwise an item matches when the
      # name's words are in its name ({.carried_name_pattern}) and one of them
      # is the item's own noun (its GameObj noun, as DR sends it), so words
      # from a long name's description never match on their own: "red flower"
      # is not the "silk cloak embroidered with a red flower" (noun cloak), and
      # "lockpick" is not the "lockpick ring". An item with no noun never
      # matches.
      #
      # @param items [Array<GameObj>, nil] e.g. {GameObj.inv}
      # @param name [String] a noun phrase or "#<id>"
      # @return [Array<String>]
      # @api private
      def carried_ids(items, name)
        id = name.to_s.strip[ITEM_ID_REF_PATTERN, 1]
        pattern = id ? nil : carried_name_pattern(name)
        return [] if id.nil? && pattern.nil?

        words = name.to_s.downcase.split
        Array(items).filter_map do |obj|
          obj_id = held_obj_id(obj)
          next unless obj_id
          next(obj_id == id ? obj_id : nil) if id

          noun = obj.noun.to_s.downcase
          obj_id if !noun.empty? && words.include?(noun) && obj.name.to_s.match?(pattern)
        end.uniq
      end

      # Whether the worn list and the hands show as many items as a name asks
      # for: one, or the ordinal's number for a name starting with one ("second
      # pack" asks for two). A name starting with "other" asks for nothing here.
      #
      # @param item [Object] the name given to {.exists?}
      # @return [Boolean]
      # @api private
      def carried_at_least?(item)
        return false unless item.is_a?(String)

        words = item.strip.sub(/\Amy\s+/i, '').split
        return false if words.empty? || HELD_REF_ORDINAL_WORDS.include?(words.first.downcase)

        needed = 1
        if (ordinal = Array($ORDINALS).index(words.first.downcase))
          needed = ordinal + 1
          words.shift
        end
        return false if words.empty?

        name = words.join(' ')
        (carried_ids(GameObj.inv, name) + carried_ids([GameObj.right_hand, GameObj.left_hand], name)).uniq.size >= needed
      end

      # @param name [String]
      # @return [Boolean] whether the name, after a leading "my ", starts with
      #   an ordinal ("second") or "other"
      # @api private
      def ordinal_name?(name)
        first = name.to_s.strip.sub(/\Amy\s+/i, '').split.first
        !first.nil? && held_ref_ordinal?(first.downcase)
      end

      # @param word [String] the first word of a name, downcased
      # @return [Boolean] whether it is an ordinal ("second") or "other"
      # @api private
      def held_ref_ordinal?(word)
        HELD_REF_ORDINAL_WORDS.include?(word) || Array($ORDINALS).include?(word)
      end

      # @param obj [GameObj, nil] a hand or worn object
      # @return [String, nil] its id as a String, or nil for an empty hand
      # @api private
      def held_obj_id(obj)
        id = obj&.id
        id.nil? || id.to_s.empty? ? nil : id.to_s
      end

      # @param except [String, Integer, Array, nil]
      # @return [Array<String>] the ids as Strings, any leading "#" dropped
      # @api private
      def held_except(except)
        Array(except).map { |id| id.to_s.delete_prefix('#') }.reject(&:empty?)
      end

      # @param skip [Array<String>] ids not to return
      # @param name [String, nil] name the item must match, or nil for any
      # @return [Array<String>] distinct held ids, right hand first, not in
      #   skip and matching name
      # @api private
      def matching_held_ids(skip, name)
        [GameObj.right_hand, GameObj.left_hand].filter_map do |obj|
          id = held_obj_id(obj)
          id if id && !skip.include?(id) && (name.nil? || held_obj_matches?(obj, name))
        end.uniq
      end

      private_class_method :held_obj_matches?, :carried_name_pattern, :carried_ids, :carried_at_least?, :ordinal_name?, :held_ref_ordinal?, :held_obj_id, :held_except, :matching_held_ids

      # Checks if an item exists in a container by LOOKing at it.
      #
      # Unlike {.exists?} which uses TAP, this uses LOOK AT which can
      # find items inside containers that TAP cannot reach.
      #
      # @param item [String] item noun to look for
      # @param container [String] container noun to look in
      # @return [Boolean] true if item is found in the container
      def have_item_by_look?(item, container)
        return false unless item

        item = item.delete_prefix('my ')
        # For item IDs, don't add preposition with 'my' - just use 'in' for the container
        if container&.start_with?('#')
          preposition = 'in' if container && !(container =~ /^(in|on|under|behind|from) /i)
        else
          preposition = 'in my' if container && !(container =~ /^((in|on|under|behind|from) )?my /i)
        end

        case DRC.bput("look at #{item_ref(item)} #{preposition} #{container}", item, /^You see nothing unusual/, /^I could not find/, /^What were you referring to/)
        when /You see nothing unusual/, item
          true
        else
          false
        end
      end

      #########################################
      # COUNT ITEMS
      #########################################

      COUNT_PART_PATTERNS = [
        /and see there (?:is|are) (?<count>.+) left\./,
        /There (?:is|are) (?:only )?(?<count>.+) parts? left/,
        /There's (?:only )?(?<count>.+) parts? left/,
        /The (?:.+) has (?<count>.+) uses remaining./,
        /There are enough left to create (?<count>.+) more/,
        /You count out (?<count>.+) pieces? of material there/,
        /There (?:is|are) (?<count>.+) scrolls? left for use with crafting/
      ].freeze

      # Counts the remaining parts/uses of a stackable item.
      #
      # Iterates through ordinals (first, second, ...) to count across
      # multiple stacks. Falls back to {.count_items} if the item is
      # not stackable.
      #
      # @param item [String] item noun to count
      # @return [Integer] total number of parts across all stacks
      #
      # @example
      #   DRCI.count_item_parts("leather")  #=> 45
      def count_item_parts(item)
        count = 0
        # Item IDs (starting with #) are unique, so we count once without ordinals
        items_to_count = item&.start_with?('#') ? [item] : $ORDINALS.map { |ord| "#{ord} #{item}" }

        items_to_count.each do |item_with_ordinal|
          result = DRC.bput("count #{item_ref(item_with_ordinal)}",
                            'I could not find what you were referring to.',
                            'tell you much of anything.',
                            *COUNT_PART_PATTERNS)
          if result == 'I could not find what you were referring to.'
            break
          elsif result == 'tell you much of anything.'
            Lich::Messaging.msg("bold", "DRCI: count_item_parts called on non-stackable item: #{item}")
            count = count_items(item)
            break
          else
            # Try to match against our count patterns
            match = COUNT_PART_PATTERNS.lazy.filter_map { |pat| result.match(pat) }.first
            if match
              countval = match[:count].tr('-', ' ')
              if countval.match?(/\A\d+\z/)
                count += Integer(countval)
              else
                count += DRC.text2num(countval)
              end
            end
          end
          waitrt?
        end
        count
      end

      # Counts matching items in the container inferred by tapping the item.
      #
      # Taps the item to determine which container it is in, then
      # delegates to {.count_items_in_container}.
      #
      # @param item [String] item noun to count
      # @return [Integer] number of matching items in the inferred container
      #
      # @see .count_items_in_container
      def count_items(item)
        tap_result = tap(item)
        match = tap_result&.match(/inside your (?<container>.*)/)
        return 0 unless match

        count_items_in_container(item, match[:container])
      end

      # Counts matching items in a specific container via RUMMAGE.
      #
      # @param item [String] item noun to count
      # @param container [String] container noun to rummage
      # @return [Integer] number of matching items found
      #
      # @see .count_items
      def count_items_in_container(item, container)
        contents = DRC.bput("rummage /C #{item.split.last} in #{item_ref(container)}", /^You rummage .*/, /That would accomplish nothing/)
        # This regexp avoids counting the quoted item name in the message, as
        # well as avoiding finding the item as a substring of other items.
        contents.scan(/ #{item}\W/).size
      end

      # Counts how many more lockpicks a lockpick stacker can hold.
      #
      # Uses APPRAISE QUICK to determine remaining capacity.
      #
      # @param container [String] lockpick ring/stacker noun
      # @return [Integer] number of additional lockpicks that can fit
      #
      # @see https://elanthipedia.play.net/Lockpick_rings
      def count_lockpick_container(container)
        result = DRC.bput("appraise #{item_ref(container)} quick", /it appears to be full/, /it might hold an additional \d+/, /\d+ lockpicks would probably fit/)
        waitrt?
        result.scan(/\d+/).first.to_i
      end

      # Lists boxes in a container via RUMMAGE /B.
      #
      # @param container [String] container noun to rummage
      # @return [Array<String>] list of box descriptions
      def get_box_list_in_container(container)
        DRC.rummage('B', container)
      end

      # Lists scrolls in a container via RUMMAGE /SC.
      #
      # @param container [String] container noun to rummage
      # @return [Array<String>] list of scroll descriptions
      def get_scroll_list_in_container(container)
        DRC.rummage('SC', container)
      end

      # Counts items in a Necromancer material stacker via STUDY.
      #
      # @param necro_stacker [String] stacker noun
      # @return [Integer] number of items currently held
      def count_necro_stacker(necro_stacker)
        result = DRC.bput("study #{item_ref(necro_stacker)}", /currently holds \d+ items/)
        result.scan(/\d+/).first.to_i
      end

      # Counts all lockpick boxes across configured containers.
      #
      # Checks the picking_box_source, picking_box_sources, blacklist, and
      # too_hard containers from settings.
      #
      # @param settings [OpenStruct] user settings from get_settings
      # @return [Integer] total number of boxes across all containers
      def count_all_boxes(settings)
        current_box_count = 0

        [
          settings.picking_box_source,
          settings.pick['picking_box_sources'],
          settings.pick['blacklist_container'],
          settings.pick['too_hard_container']
        ].flatten.uniq.reject { |container|
          container.to_s.empty?
        }.each { |container|
          current_box_count += get_box_list_in_container(container).size
        }

        current_box_count
      end

      #########################################
      # STOW ITEM
      #########################################

      # Stows whatever is held in both hands.
      #
      # Skips empty hands. Both occupied hands are always attempted, left
      # first: a failed left stow does not stop the right hand being stowed.
      #
      # @return [Boolean] true when each hand was empty or stowed; false when
      #   either stow failed (the other hand was still attempted)
      #
      # @see .stow_hand
      def stow_hands
        left_ok = !DRC.left_hand || stow_hand('left')
        right_ok = !DRC.right_hand || stow_hand('right')
        left_ok && right_ok
      end

      BRAID_TOO_LONG_PATTERN = /The braided (?<braid_name>.+) is too long/.freeze

      # Stows whatever is in the specified hand.
      #
      # Handles braids that are too long by disposing them as trash.
      #
      # @param hand [String] "right" or "left"
      # @param retries [Integer] remaining retry attempts before giving up (default 3)
      # @return [Boolean] true if the hand is now empty
      # @api private
      def stow_hand(hand, retries: 3)
        if retries <= 0
          Lich::Messaging.msg("bold", "DRCI: stow_hand exceeded max retries")
          return false
        end

        result = DRC.bput("stow #{hand}", BRAID_TOO_LONG_PATTERN, CONTAINER_IS_CLOSED_PATTERNS, STOW_ITEM_SUCCESS_PATTERNS, STOW_ITEM_FAILURE_PATTERNS, STOW_ITEM_RETRY_PATTERNS)
        braid_match = result&.match(BRAID_TOO_LONG_PATTERN)
        if braid_match
          dispose_trash(DRC.get_noun(braid_match[:braid_name]))
        elsif STOW_ITEM_RETRY_PATTERNS.any? { |pat| pat.match?(result) }
          stow_hand(hand, retries: retries - 1)
        elsif STOW_ITEM_SUCCESS_PATTERNS.any? { |pat| pat.match?(result) }
          true
        else
          false
        end
      end

      #########################################
      # GET ITEM
      #########################################

      # Gets an item only if not already held in either hand.
      #
      # Avoids getting a duplicate when you already have the item.
      # Returns true if the item is already in hand or was successfully
      # retrieved.
      #
      # @param item [String] item noun to get
      # @param container [String, nil] container to get from, or nil for default
      # @return [Boolean] true if item is now in hand
      #
      # @example
      #   DRCI.get_item_if_not_held?("almanac")
      #   DRCI.get_item_if_not_held?("sword", "backpack")
      #
      # @see .get_item?
      def get_item_if_not_held?(item, container = nil)
        return false unless item
        return true if in_hands?(item)

        return get_item(item, container)
      end

      # Gets an item, optionally from a specific container.
      #
      # Predicate-named convenience wrapper for {.get_item}.
      #
      # @param item [String] item noun to get
      # @param container [String, Array<String>, nil] container noun, array of containers to try, or nil
      # @return [Boolean] true if item was retrieved successfully
      #
      # @example Get from default storage
      #   DRCI.get_item?("sword")
      #
      # @example Get from specific container
      #   DRCI.get_item?("bandages", "backpack")
      #
      # @see .put_away_item? Inverse operation
      def get_item?(item, container = nil)
        get_item(item, container)
      end

      # Gets an item, optionally from a specific container.
      #
      # Accepts a single container or an array of containers to try in order.
      # Delegates to {.get_item_safe} with "my " prefix qualification.
      #
      # @param item [String] item noun to get
      # @param container [String, Array<String>, nil] container(s) to try, or nil for default
      # @return [Boolean] true if item was retrieved successfully
      # @api private
      def get_item(item, container = nil)
        if container.is_a?(Array)
          container.each do |c|
            return true if get_item_safe(item, c)
          end
          return false
        end
        get_item_safe(item, container)
      end

      # Gets an item with "my " prefix on item and container names.
      #
      # @param item [String] item noun to get
      # @param container [String, nil] container noun, or nil for default
      # @return [Boolean] true if item was retrieved successfully
      # @api private
      def get_item_safe?(item, container = nil)
        item = item_ref(item)
        container = item_ref(container) if container && !(container =~ /^(in|on|under|behind|from) /i)
        get_item_unsafe(item, container)
      end

      def get_item_safe(item, container = nil)
        get_item_safe?(item, container)
      end

      # Gets an item without "my " prefix qualification.
      #
      # Issues the GET command, then verifies success by checking whether
      # the item's noun appears in either hand via the XML game-object
      # feed (+in_hands?+) rather than relying on text-pattern matching
      # of the game response. This avoids false positives from combat
      # messages (e.g. "You get a startling sensation" matching +/^You get/+).
      #
      # The success and failure patterns are still passed to +bput+ so it
      # returns promptly once the game has responded, but the return value
      # of +bput+ is not used to determine success.
      #
      # A short polling loop (up to 1 second) accommodates XML feed lag
      # between the text response and the GameObj update.
      #
      # A +"#<id>"+ reference has no noun ({DRC.get_noun} returns nil), so it
      # is verified by that exact id being in hand (see {.in_hand?}).
      #
      # @param item [String] item name (unqualified) or "#<id>"
      # @param container [String, nil] container name (unqualified), or nil
      # @return [Boolean] true if item was retrieved successfully
      # @api private
      #
      # @example Basic retrieval
      #   get_item_unsafe("backpack")  #=> true (if backpack is now in hand)
      #
      # @example With container
      #   get_item_unsafe("sword", "chest")  #=> true
      #
      # @see .in_hands?
      # @see .get_item?
      def get_item_unsafe(item, container = nil)
        from = container
        from = "from #{container}" if container && !(container =~ /^(in|on|under|behind|from) /i)

        target = item.to_s.match?(ITEM_ID_REF_PATTERN) ? item : DRC.get_noun(item)
        DRC.bput("get #{item} #{from}", GET_ITEM_FAILURE_PATTERNS, GET_ITEM_SUCCESS_PATTERNS)

        10.times do
          break if in_hands?(target)
          sleep 0.1
        end

        return true if in_hands?(target)
        return get_item_from_eddy_portal?(item, container) if container =~ /\bportal\b/i

        false
      end

      # Gets an item from an eddy portal after forcing a content refresh.
      #
      # Workaround for a game change where you must LOOK in the portal
      # before its contents are available for retrieval.
      #
      # @param item [String] item name to get
      # @param container [String] portal container reference
      # @return [Boolean] true if item was retrieved successfully
      #
      # @see http://forums.play.net/forums/DragonRealms/Discussions%20with%20DragonRealms%20Staff%20and%20Players/Game%20Master%20and%20Official%20Announcements/view/1899
      # @api private
      def get_item_from_eddy_portal?(item, container)
        # Ensure the eddy is open then look in it to force the contents to be loaded.
        return false unless DRCI.open_container?('my eddy') && DRCI.look_in_container('portal in my eddy')

        from = container
        from = "from #{container}" if container && !(container =~ /^(in|on|under|behind|from) /i)
        case DRC.bput("get #{item} #{from}", GET_ITEM_SUCCESS_PATTERNS, GET_ITEM_FAILURE_PATTERNS)
        when *GET_ITEM_SUCCESS_PATTERNS
          return true
        else
          return false
        end
      end

      #########################################
      # TIE/UNTIE ITEM
      #########################################

      # Ties an item, optionally to a specific container.
      #
      # True only when the item is tied afterwards (tied now, or already tied).
      # An empty container can't be tied off, so that reply is false; use
      # {.tie_item_result} to tell it apart from a failure.
      #
      # @param item [String] item noun to tie
      # @param container [String, nil] container to tie to, or nil for default
      # @return [Boolean] true if item is tied
      #
      # @example Tie to belt
      #   DRCI.tie_item?("pouch", "belt")
      #
      # @see .tie_item_result
      # @see .untie_item? Inverse operation
      def tie_item?(item, container = nil)
        %i[tied already_tied].include?(tie_item_result(item, container))
      end

      # Ties an item and reports what happened.
      #
      # With no container, "You attach ..." is not a success
      # ({TIE_OFF_SUCCESS_PATTERNS}): it is a late WEAR reply, so the TIE goes
      # on reading for its own.
      #
      # @param item [String] item noun to tie
      # @param container [String, nil] container to tie to, or nil for default
      # @return [Symbol] +:tied+, +:already_tied+, +:empty+ (an empty container
      #   can't be tied off -- nothing was tied), or +:failed+ (including no reply)
      #
      # @example
      #   DRCI.tie_item_result("pouch") #=> :empty
      #
      # @see .tie_item?
      def tie_item_result(item, container = nil)
        place = container ? "to #{item_ref(container)}" : nil
        success = container ? TIE_ITEM_SUCCESS_PATTERNS : TIE_OFF_SUCCESS_PATTERNS
        case DRC.bput("tie #{item_ref(item)} #{place}", success, TIE_ITEM_EMPTY_PATTERN, TIE_ITEM_FAILURE_PATTERNS)
        when TIE_ITEM_ALREADY_TIED_PATTERN
          :already_tied
        when *success
          :tied
        when TIE_ITEM_EMPTY_PATTERN
          :empty
        else
          :failed
        end
      end

      # Unties an item, optionally from a specific container.
      #
      # @param item [String] item noun to untie
      # @param container [String, nil] container to untie from, or nil for default
      # @return [Boolean] true if item was untied successfully
      #
      # @see .tie_item? Inverse operation
      def untie_item?(item, container = nil)
        place = container ? "from #{item_ref(container)}" : nil
        case DRC.bput("untie #{item_ref(item)} #{place}", UNTIE_ITEM_SUCCESS_PATTERNS, UNTIE_ITEM_FAILURE_PATTERNS)
        when *UNTIE_ITEM_SUCCESS_PATTERNS
          true
        else
          false
        end
      end

      #########################################
      # WEAR ITEM
      #########################################

      # Wears an item from your hands.
      #
      # Issues the WEAR command with "my " prefix qualification.
      #
      # @param item [String] item noun to wear
      # @return [Boolean] true if item was worn successfully
      #
      # @example
      #   DRCI.wear_item?("cloak")
      #
      # @see .remove_item? Inverse operation
      def wear_item?(item)
        wear_item_safe?(item)
      end

      # Wears an item with "my " prefix qualification.
      #
      # @param item [String] item noun to wear
      # @return [Boolean] true if item was worn successfully
      # @api private
      def wear_item_safe?(item)
        wear_item_unsafe?(item_ref(item))
      end

      # Seconds {.wear_item_unsafe?} keeps reading for the WEAR's own reply
      # after its bput matched a line that wasn't it ({.wear_confirmed?}).
      WEAR_CONFIRM_TIMEOUT = 5

      # Pause between reads while that wait finds no line.
      WEAR_CONFIRM_POLL_INTERVAL = 0.1

      # Extra reads that wait allows on top of its polls. The loop runs at
      # most polls + this many times, shared between lines and empty polls,
      # so it ends even if lines keep coming and the clock stands still.
      WEAR_CONFIRM_MAX_LINES = 500

      # {WEAR_ITEM_SUCCESS_PATTERNS}, each widened to the whole line, so the
      # text bput returns is the whole reply and can be checked for the item's
      # noun ({.wear_reply_names?}). Two patterns match mid-line, after the
      # item's name ("You dislocate the segments on your clerical collar ...,
      # then put it on around your neck."), so the line start must be kept
      # too. Anchored patterns still match only at the start of the line.
      WEAR_REPLY_LINE_PATTERNS = WEAR_ITEM_SUCCESS_PATTERNS.map { |pattern| Regexp.new("^.*(?:#{pattern.source}).*", pattern.options) }.freeze

      # Wears an item without "my " prefix qualification.
      #
      # When the item in hand has an id ({.held_id}), a success line is the
      # WEAR's reply only if it names the item ({.wear_reply_names?}: every
      # WEAR reply in the DR logs does, and combat lines such as "You manage
      # to remain upright!" or "You spin around to face ..." don't), and the
      # WEAR counts only once the item is worn ({.worn_off_hand?}): in the
      # worn list (GameObj.inv) or out of both hands. On DR the hand tag and
      # the worn list arrive before the reply text, so the real reply settles
      # it at once. Any other success line, even one read after the parser
      # already shows the item worn, makes the WEAR read on for its own reply
      # ({.wear_confirmed?}), so that reply is not left for the next command.
      # With no id (a name that matches no held item, or both hands) the reply
      # alone decides, as before.
      #
      # @param item [String] item name (unqualified)
      # @return [Boolean] true if item was worn successfully
      # @api private
      def wear_item_unsafe?(item)
        id = held_id(item)
        noun = id && held_noun(id)
        result = item_bput("wear #{item}", WEAR_REPLY_LINE_PATTERNS, WEAR_ITEM_FAILURE_PATTERNS)
        case result
        when PlayerSuccess
          id.nil? || worn_off_hand?(id) || wear_confirmed?(id, noun)
        when *WEAR_ITEM_SUCCESS_PATTERNS
          return true if id.nil?
          return true if wear_reply_names?(result, noun) && worn_off_hand?(id)

          wear_confirmed?(id, noun)
        else
          false
        end
      end

      # Whether the item with this id is worn now: in the worn list, or in
      # neither hand (a legacy worn list carries no ids, and an item can
      # change id as it is worn). Sends no game command.
      #
      # @param id [String] item id, without "#"
      # @return [Boolean]
      # @api private
      def worn_off_hand?(id)
        return true if (GameObj.inv || []).any? { |obj| obj.id.to_s == id }

        !held_ids.include?(id)
      end

      # The noun of the held item with this id, from its hand tag.
      #
      # @param id [String] item id, without "#"
      # @return [String, nil] nil when no hand holds it or the tag has no noun
      # @api private
      def held_noun(id)
        obj = [GameObj.right_hand, GameObj.left_hand].find { |hand| held_obj_id(hand) == id }
        noun = obj ? obj.noun.to_s.strip : ''
        noun.empty? ? nil : noun
      end

      # Whether a success line names the item, as every WEAR reply in the DR
      # logs does ("You attach a soft gem pouch to your belt."). True when
      # the noun is unknown.
      #
      # @param line [String]
      # @param noun [String, nil]
      # @return [Boolean]
      # @api private
      def wear_reply_names?(line, noun)
        noun.nil? || line.match?(/\b#{Regexp.escape(noun)}\b/i)
      end

      # Reads on after a WEAR whose bput matched a line that was not its own
      # reply, until that reply: a failure reply is false; a success reply
      # that names the item (or the player's reply for it) with the item
      # worn is true. Bounded by {WEAR_CONFIRM_TIMEOUT} and by a count of
      # polls and lines; at the end, the item being worn decides. Reads with
      # bare +get?+, as {DRC.bput} does: it is private (lib/global_defs.rb).
      #
      # @param id [String] item id, without "#"
      # @param noun [String, nil] the item's noun, from its hand tag
      # @return [Boolean]
      # @api private
      def wear_confirmed?(id, noun)
        player = GearMessages.patterns('wear')
        deadline = Time.now + WEAR_CONFIRM_TIMEOUT
        polls = (WEAR_CONFIRM_TIMEOUT / WEAR_CONFIRM_POLL_INTERVAL).ceil
        (polls + WEAR_CONFIRM_MAX_LINES).times do
          break if Time.now >= deadline

          line = get?
          if line.nil?
            sleep WEAR_CONFIRM_POLL_INTERVAL
            next
          end
          return false if WEAR_ITEM_FAILURE_PATTERNS.any? { |pattern| line.match?(pattern) }

          reply = player.any? { |pattern| line.match?(pattern) } ||
                  (WEAR_ITEM_SUCCESS_PATTERNS.any? { |pattern| line.match?(pattern) } && wear_reply_names?(line, noun))
          return true if reply && worn_off_hand?(id)
        end
        worn_off_hand?(id)
      end
      private_class_method :worn_off_hand?, :held_noun, :wear_reply_names?, :wear_confirmed?

      #########################################
      # REMOVE ITEM
      #########################################

      # Removes a worn item into your hands.
      #
      # Issues the REMOVE command with "my " prefix qualification.
      #
      # @param item [String] item noun to remove
      # @return [Boolean] true if item was removed successfully
      #
      # @example
      #   DRCI.remove_item?("cloak")
      #
      # @see .wear_item? Inverse operation
      def remove_item?(item)
        remove_item_safe?(item)
      end

      # Removes a worn item with "my " prefix qualification.
      #
      # @param item [String] item noun to remove
      # @return [Boolean] true if item was removed successfully
      # @api private
      def remove_item_safe?(item)
        remove_item_unsafe?(item_ref(item))
      end

      # Removes a worn item without "my " prefix qualification.
      #
      # @param item [String] item name (unqualified)
      # @return [Boolean] true if item was removed successfully
      # @api private
      def remove_item_unsafe?(item)
        case item_bput("remove #{item}", REMOVE_ITEM_SUCCESS_PATTERNS, REMOVE_ITEM_FAILURE_PATTERNS)
        when *REMOVE_ITEM_SUCCESS_PATTERNS, PlayerSuccess
          return true
        else
          return false
        end
      end

      #########################################
      # STOW ITEM
      #########################################

      # Stows an item into its default container (per STORE HELP settings).
      #
      # Issues the STOW command with "my " prefix qualification.
      # Retries automatically on retry-pattern responses.
      #
      # @param item [String] item noun to stow
      # @return [Boolean] true if item was stowed successfully
      #
      # @example
      #   DRCI.stow_item?("sword")
      #
      # @see .put_away_item? For stowing into a specific container
      def stow_item?(item)
        stow_item_safe?(item)
      end

      # Stows an item with "my " prefix qualification.
      #
      # @param item [String] item noun to stow
      # @return [Boolean] true if item was stowed successfully
      # @api private
      def stow_item_safe?(item)
        stow_item_unsafe?(item_ref(item))
      end

      # Stows an item without "my " prefix qualification.
      #
      # @param item [String] item name (unqualified)
      # @param retries [Integer] remaining retry attempts before giving up (default 3)
      # @return [Boolean] true if item was stowed successfully
      #
      # @note Without "my " prefix, may attempt to stow an item on the ground
      #   rather than one in your inventory.
      # @api private
      def stow_item_unsafe?(item, retries: 3)
        if retries <= 0
          Lich::Messaging.msg("bold", "DRCI: stow_item_unsafe? exceeded max retries")
          return false
        end

        case DRC.bput("stow #{item}", CONTAINER_IS_CLOSED_PATTERNS, STOW_ITEM_SUCCESS_PATTERNS, STOW_ITEM_FAILURE_PATTERNS, STOW_ITEM_RETRY_PATTERNS)
        when *STOW_ITEM_RETRY_PATTERNS
          return stow_item_unsafe?(item, retries: retries - 1)
        when *STOW_ITEM_SUCCESS_PATTERNS
          return true
        else
          return false
        end
      end

      #########################################
      # LOWER ITEM
      #########################################

      # Lowers a held item to the ground (feet slot).
      #
      # Determines which hand holds the item ({.held_hand}), then issues
      # LOWER GROUND for that hand.
      #
      # @param item [String] item noun or "#<id>" to lower
      # @return [Boolean] true if item was lowered successfully, false if not held or failed
      #
      # @example
      #   DRCI.lower_item?("sword")
      def lower_item?(item)
        hand = held_hand(item)
        return false unless hand

        case DRC.bput("lower ground #{hand}", *LOWER_SUCCESS_PATTERNS, *LOWER_FAILURE_PATTERNS)
        when *LOWER_SUCCESS_PATTERNS
          true
        else
          false
        end
      end

      # Lifts an item from the ground, optionally stowing it afterward.
      #
      # @param item [String, nil] item noun to lift (uses last word only)
      # @param stow [String, Boolean, nil] if a String, puts item in that container;
      #   if true, stows to default container; if nil/false, just lifts
      # @return [Boolean] true if lifted (and optionally stowed) successfully
      #
      # @example Lift only
      #   DRCI.lift?("sword")
      #
      # @example Lift and stow to default
      #   DRCI.lift?("sword", true)
      #
      # @example Lift and put in specific container
      #   DRCI.lift?("sword", "backpack")
      def lift?(item = nil, stow = nil)
        return false unless item

        item = item.split.last # Necessary until adjectives are implemented for lift
        case DRC.bput("lift #{item}", LIFT_SUCCESS_PATTERNS, LIFT_FAILURE_PATTERNS)
        when *LIFT_SUCCESS_PATTERNS
          if stow.is_a?(String)
            put_away_item?(item, stow)
          elsif stow
            stow_item?(item)
          else
            true
          end
        else
          false
        end
      end

      #########################################
      # CHECK CONTAINER CONTENTS
      #########################################

      # Checks if a container is empty by looking inside it.
      #
      # @param container [String] container noun to check
      # @return [Boolean, nil] true if empty, false if not empty,
      #   nil if unable to determine (e.g., cannot open or look in container)
      def container_is_empty?(container)
        look_in_container(container)&.empty?
      end

      # Returns a list of item descriptions from the `INVENTORY <type|slot>` verb output.
      #
      # @param type [String] inventory type: armor, weapon, fluff, container,
      #   combat, or any slot from INVENTORY SLOTS LIST
      # @return [Array<String>] item descriptions with articles stripped
      #
      # @example
      #   DRCI.get_inventory_by_type('combat')
      #   #=> ["steel plate helm", "dark leather jerkin with reinforced seams"]
      #
      # @see EquipmentManager#get_combat_items
      def get_inventory_by_type(type = 'combat')
        start_pattern = /^All of your |^You aren't wearing anything like that|^Both of your hands are empty/
        end_pattern = /^\[Use INVENTORY HELP/

        snapshot = Lich::Util.issue_command(
          "inventory #{type}",
          start_pattern,
          end_pattern,
          timeout: 5,
          usexml: false,
          include_end: false
        )

        if snapshot.nil? || snapshot.empty?
          Lich::Messaging.msg("bold", "DRCI: No inventory data for type '#{type}'. Valid options: ARMOR, WEAPON, FLUFF, CONTAINER, COMBAT, or any slot from INVENTORY SLOTS LIST.")
          return []
        end

        items_at_feet = snapshot.any? { |line| line.strip.start_with?('Lying at your feet') }

        snapshot
          .map(&:strip)
          .reject { |line| start_pattern.match?(line) || line.empty? }
          .take_while { |line| !items_at_feet || !line.start_with?('Lying at your feet') }
          .map { |item| item.gsub(/^(a|an|some)\s+/, '').gsub(/\s+\(closed\)/, '') }
      end

      # Lists items in a container using RUMMAGE or LOOK.
      #
      # RUMMAGE returns full tap descriptions (e.g., "grey ice skates with black laces").
      # LOOK returns short names (e.g., "grey ice skates"), which is easier to parse.
      #
      # @param container [String] container noun to inspect
      # @param verb [String] "rummage" or "look"
      # @return [Array<String>, nil] list of item descriptions, or nil on failure
      #
      # @example
      #   DRCI.get_item_list("backpack", "look")
      #
      # @see .rummage_container
      # @see .look_in_container
      def get_item_list(container, verb = 'rummage')
        case verb
        when /^(r|rummage)$/i
          rummage_container(container)
        when /^(l|look)$/i
          look_in_container(container)
        end
      end

      # Lists items in a container via RUMMAGE.
      #
      # Returns full tap descriptions. Automatically opens closed containers
      # before rummaging.
      #
      # @param container [String] container noun to rummage
      # @param retries [Integer] remaining retry attempts before giving up (default 2)
      # @return [Array<String>, nil] list of item descriptions, or nil if cannot access container
      def rummage_container(container, retries: 2)
        list_container_contents("rummage", container, retries: retries) do |contents|
          match = contents.match(/You rummage through .* and see (?:a|an|some) (?<items>.*)\./)
          next [] unless match

          match[:items] # Get string of just the comma separated item list
            .sub(/ and (?=a|an|some)/, ", ") # replace " and " for the last item into " , "
            .split(/, (?:a|an|some) /) # Split at a, an, or some, but only when it follows a comma
        end
      end

      # Lists items in a container via LOOK IN.
      #
      # Returns short item names. Automatically opens closed containers
      # before looking.
      #
      # @param container [String] container noun to look in
      # @param retries [Integer] remaining retry attempts before giving up (default 2)
      # @return [Array<String>, nil] list of item descriptions, or nil if cannot access container
      def look_in_container(container, retries: 2)
        list_container_contents("look in", container, retries: retries) do |contents|
          match = contents.match(/In the .* you see (?:some|an|a) (?<items>.*)\./)
          next [] unless match

          match[:items]
            .split(/(?:,|and) (?:some|an|a)/)
            .map(&:strip)
        end
      end

      # Shared implementation for listing container contents with retry and
      # closed-container recovery. Callers provide a block to parse the
      # game response into an item list.
      #
      # @param verb [String] command verb ("rummage" or "look in")
      # @param container [String] container noun
      # @param retries [Integer] remaining retry attempts
      # @yield [String] game response text for parsing
      # @yieldreturn [Array<String>] parsed item list
      # @return [Array<String>, nil] parsed items, empty array if empty, nil on failure
      #
      # @api private
      def list_container_contents(verb, container, retries: 2, &parse_block)
        container = item_ref(container)

        if retries <= 0
          Lich::Messaging.msg("bold", "DRCI: #{verb} exceeded max retries")
          return nil
        end

        contents = DRC.bput("#{verb} #{container}", CONTAINER_IS_CLOSED_PATTERNS, RUMMAGE_SUCCESS_PATTERNS, RUMMAGE_FAILURE_PATTERNS)
        case contents
        when *RUMMAGE_FAILURE_PATTERNS
          Lich::Messaging.msg("bold", "DRCI: Unable to #{verb} '#{container}'.")
          nil
        when *CONTAINER_IS_CLOSED_PATTERNS
          unless open_container?(container)
            Lich::Messaging.msg("bold", "DRCI: Unable to open '#{container}' for #{verb}.")
            return nil
          end

          list_container_contents(verb, container, retries: retries - 1, &parse_block)
        when /there is nothing/i
          []
        else
          parse_block.call(contents)
        end
      end

      #########################################
      # PUT AWAY ITEM
      #########################################

      # Puts away a held item, optionally into a specific container.
      #
      # If no container is specified, uses the default stow location.
      # Accepts an array of containers to try in order (useful when
      # some may be full).
      #
      # @param item [String] item noun to put away
      # @param container [String, Array<String>, nil] container noun, array of containers, or nil
      # @return [Boolean] true if item was put away successfully
      #
      # @example Stow to default location
      #   DRCI.put_away_item?("sword")
      #
      # @example Put in specific container
      #   DRCI.put_away_item?("sword", "backpack")
      #
      # @example Try multiple containers
      #   DRCI.put_away_item?("gem", ["pouch", "sack", "backpack"])
      #
      # @see .get_item? Inverse operation
      def put_away_item?(item, container = nil)
        if container.is_a?(Array)
          container.each do |c|
            return true if put_away_item_safe?(item, c)
          end
          return false
        end
        put_away_item_safe?(item, container)
      end

      # Puts away an item with "my " prefix on item and container names.
      #
      # @param item [String] item noun to put away
      # @param container [String, nil] container noun, or nil for default
      # @return [Boolean] true if item was put away successfully
      # @api private
      def put_away_item_safe?(item, container = nil)
        put_away_item_unsafe?(item_ref(item), item_ref(container))
      end

      # Puts away an item without "my " prefix qualification.
      #
      # Supports custom prepositions (e.g., "on", "under") and retries
      # on closed containers or retry-pattern responses.
      #
      # @param item [String] item name (unqualified)
      # @param container [String, nil] container name (unqualified), or nil for default stow
      # @param preposition [String] container preposition ("in", "on", "under", etc.)
      # @param retries [Integer] remaining retry attempts before giving up (default 3)
      # @return [Boolean] true if item was put away successfully
      # @api private
      def put_away_item_unsafe?(item, container = nil, preposition = "in", retries: 3)
        if retries <= 0
          Lich::Messaging.msg("bold", "DRCI: put_away_item_unsafe? exceeded max retries")
          return false
        end

        command = "put #{item} #{preposition} #{container}" if container
        command = "stow #{item}" unless container
        result = DRC.bput(command, CONTAINER_IS_CLOSED_PATTERNS, PUT_AWAY_ITEM_SUCCESS_PATTERNS, PUT_AWAY_ITEM_FAILURE_PATTERNS, PUT_AWAY_ITEM_RETRY_PATTERNS)
        case result
        when *CONTAINER_IS_CLOSED_PATTERNS
          return false unless container && open_container?(container)

          return put_away_item_unsafe?(item, container, preposition, retries: retries - 1)
        when *PUT_AWAY_ITEM_RETRY_PATTERNS
          return put_away_item_unsafe?(item, container, preposition, retries: retries - 1)
        when *PUT_AWAY_ITEM_SUCCESS_PATTERNS
          return true
        when *PUT_AWAY_ITEM_FAILURE_PATTERNS
          return false
        else
          return false
        end
      end

      # Puts away a held item and reports what happened, where
      # {.put_away_item_unsafe?} only says whether it worked.
      #
      # Sends the command {.put_away_item_unsafe?} sends for the same
      # arguments: "put <item> <preposition> <container>", or "stow <item>"
      # without a container. Names are sent as given, with no "my " added, so
      # "bin" is a bin in the room; pass "#<id>", {.worn_ref}, or
      # {.item_ref} for an item of yours. A closed container is opened and the
      # put tried again, and a retry reply sends it again, as there, each
      # using up one of +retries+.
      #
      # +:put+ is exactly when {.put_away_item_unsafe?} would return true, with
      # one addition: a "#<id>" item that was in hand when the command went
      # out and is in neither hand when no reply came (the {.dispose_trash}
      # rule: the reply was lost, the item is gone).
      #
      # @param item [String, Integer] item to put away, e.g. "#41234567" or
      #   "my leather"; surrounding whitespace is dropped. An Integer is an
      #   id, sent as "#<id>". A String is sent as written, so a digits-only
      #   String such as {.held_id}'s result is a name to the game, not an
      #   id: pass "##{DRCI.held_id('leather')}" (or the id as an Integer).
      # @param container [String, Integer, nil] container, e.g. "#758550",
      #   "my bucket" or "bin"; surrounding whitespace is dropped. An Integer
      #   is an id; nil stows
      # @param preposition [String] "in", "on", "under", etc.
      # @param retries [Integer] attempts left; at 0 or below nothing is sent
      # @return [Symbol]
      #   +:put+ a {PUT_AWAY_ITEM_SUCCESS_PATTERNS} reply, or the lost-reply
      #   case above;
      #   +:not_holding+ a {PUT_AWAY_ITEM_NOT_HOLDING_PATTERNS} reply;
      #   +:missing+ a {PUT_AWAY_ITEM_MISSING_PATTERNS} reply, or no item
      #   given (nothing sent);
      #   +:no_room+ a {PUT_AWAY_ITEM_NO_ROOM_PATTERNS} reply;
      #   +:closed+ the container is closed and could not be opened (or there
      #   is no container to open);
      #   +:refused+ any other {PUT_AWAY_ITEM_FAILURE_PATTERNS} reply, or
      #   retries used up;
      #   +:timeout+ no reply matched, unless the lost-reply case applies
      #   (the item is still held, was not held, or is not a "#<id>")
      #
      # @example "my leather" named the worn "sinuous leathers", not the held leather
      #   DRCI.put_away_item_result('my leather', '#758550') #=> :not_holding
      #
      # @example By id, into a room bin
      #   DRCI.put_away_item_result('#2222485', 'bin') #=> :put
      #
      # @see .put_away_item_unsafe?
      def put_away_item_result(item, container = nil, preposition: 'in', retries: 3)
        item = item.is_a?(Integer) ? "##{item}" : item.to_s.strip
        container = container.is_a?(Integer) ? "##{container}" : container&.to_s&.strip
        return :missing if item.empty?

        if retries <= 0
          Lich::Messaging.msg("bold", "DRCI: put_away_item_result exceeded max retries")
          return :refused
        end

        command = container ? "put #{item} #{preposition} #{container}" : "stow #{item}"
        id = item.to_s[ITEM_ID_REF_PATTERN, 1]
        held_before = id && id_in_hand?(id, 'either')
        # The same patterns as put_away_item_unsafe?, so the same line ends the
        # wait. The failure groupings go before the rest of the failures
        # because bput returns only the part of the line its first matching
        # pattern matched: "You just can't get the brazier to fit in the
        # satchel, no matter how you arrange it." must come back as "no
        # matter how you arrange it", not "You just can't get".
        case DRC.bput(command, CONTAINER_IS_CLOSED_PATTERNS, PUT_AWAY_ITEM_SUCCESS_PATTERNS,
                      PUT_AWAY_ITEM_NOT_HOLDING_PATTERNS, PUT_AWAY_ITEM_MISSING_PATTERNS, PUT_AWAY_ITEM_NO_ROOM_PATTERNS,
                      PUT_AWAY_ITEM_FAILURE_PATTERNS, PUT_AWAY_ITEM_RETRY_PATTERNS)
        when *CONTAINER_IS_CLOSED_PATTERNS
          return :closed unless container && open_container?(container)

          put_away_item_result(item, container, preposition: preposition, retries: retries - 1)
        when *PUT_AWAY_ITEM_RETRY_PATTERNS
          put_away_item_result(item, container, preposition: preposition, retries: retries - 1)
        when *PUT_AWAY_ITEM_SUCCESS_PATTERNS
          :put
        when *PUT_AWAY_ITEM_NOT_HOLDING_PATTERNS
          :not_holding
        when *PUT_AWAY_ITEM_MISSING_PATTERNS
          :missing
        when *PUT_AWAY_ITEM_NO_ROOM_PATTERNS
          :no_room
        when *PUT_AWAY_ITEM_FAILURE_PATTERNS
          :refused
        else
          return :timeout unless held_before && !id_in_hand?(id, 'either')

          Lich::Messaging.msg("bold", "DRCI: No reply to '#{command}', but '#{item}' has left your hands; treating it as put away.")
          :put
        end
      end

      #########################################
      # OPEN/CLOSE CONTAINERS
      #########################################

      # Opens a container.
      #
      # @param container [String] container noun to open
      # @return [Boolean] true if container was opened (or already open)
      #
      # @see .close_container?
      def open_container?(container)
        case DRC.bput("open #{container}", OPEN_CONTAINER_SUCCESS_PATTERNS, OPEN_CONTAINER_FAILURE_PATTERNS)
        when *OPEN_CONTAINER_SUCCESS_PATTERNS
          return true
        end
        return false
      end

      # Closes a container.
      #
      # @param container [String] container noun to close
      # @return [Boolean] true if container was closed (or already closed)
      #
      # @see .open_container?
      def close_container?(container)
        case DRC.bput("close #{container}", CLOSE_CONTAINER_SUCCESS_PATTERNS, CLOSE_CONTAINER_FAILURE_PATTERNS)
        when *CLOSE_CONTAINER_SUCCESS_PATTERNS
          return true
        end
        return false
      end

      #########################################
      # GIVE/ACCEPT ITEM
      #########################################

      # Gives a held item to a target (player or NPC).
      #
      # Handles retry prompts, expired offers, and hand-swap scenarios.
      # Uses a 35-second timeout to allow the target time to accept.
      # A repairer who wants more coin than you carry ends the give at once
      # with one message; so do a repairer who won't work on the item and a
      # holy weapon that can't be handed over (without a message).
      #
      # @param target [String] player name or NPC noun to give to
      # @param item [String, nil] item noun, or nil to give whatever is held
      # @param retries [Integer] remaining retry attempts before giving up (default 5)
      # @return [Boolean, nil] true if accepted; false if declined, refused,
      #   short of coin or failed; nil when no known reply came (timeout)
      #
      # @example Give to NPC for repair
      #   DRCI.give_item?("Ragge", "sword")
      #
      # @see .accept_item?
      # @see GIVE_ITEM_NO_COIN_PHRASES
      def give_item?(target, item = nil, retries: 5)
        if retries <= 0
          Lich::Messaging.msg("bold", "DRCI: give_item? exceeded max retries")
          return false
        end

        command = item ? "give #{item_ref(item)} to #{target}" : "give #{target}"
        no_coin = give_item_reply_pattern(target, GIVE_ITEM_NO_COIN_PHRASES)
        not_worked = give_item_reply_pattern(target, GIVE_ITEM_NOT_WORKED_PHRASES)
        case DRC.bput(command, { 'timeout' => 35 }, /GIVE it again/, /give it to me again/, /^You don't need to specify the object/, /already has an outstanding offer/, GIVE_ITEM_SUCCESS_PATTERNS, GIVE_ITEM_FAILURE_PATTERNS, no_coin, not_worked, GIVE_ITEM_HOLY_WEAPON_PATTERN)
        when *GIVE_ITEM_SUCCESS_PATTERNS
          true
        when no_coin
          Lich::Messaging.msg("bold", "DRCI: #{target} wants more coin than you are carrying.")
          false
        when *GIVE_ITEM_FAILURE_PATTERNS, not_worked, GIVE_ITEM_HOLY_WEAPON_PATTERN
          false
        when /give it to me again/
          give_item?(target, item, retries: retries - 1)
        when /already has an outstanding offer/
          pause 5
          give_item?(target, item, retries: retries - 1)
        when /GIVE it again/
          waitrt
          give_item?(target, item, retries: retries - 1)
        when /You don't need to specify the object/
          case held_hand(item, prefer: 'right')
          when 'right'
            give_item?(target, retries: retries - 1)
          when 'left'
            case DRC.bput('swap', *SWAP_HANDS_SUCCESS_PATTERNS, *SWAP_HANDS_FAILURE_PATTERNS)
            when *SWAP_HANDS_SUCCESS_PATTERNS
              give_item?(target, retries: retries - 1)
            else
              false
            end
          else
            Lich::Messaging.msg("bold", "DRCI: give_item? could not find '#{item}' in either hand")
            false
          end
        end
      end

      # A line in which the giver itself says one of the phrases: it starts
      # with the giver's name (after at most "A", "An" or "The" and one more
      # word, then up to two capitalised title words: "A clerk", "The Crafty
      # Lady Verrys", "Crafty Lady Verrys") and the phrase is inside the
      # quote that follows. "Bob says, ...", "Kalak says to Verrys, ...",
      # "Mallory asks Catrox, ..." and a name inside the quote don't match,
      # so other players can't fake the reply. A blank or nil target names no
      # one, so its pattern matches nothing.
      #
      # @param target [String, nil] the name the item is given to
      # @param phrases [Array<String>] the reply texts, matched without regard to case
      # @return [Regexp]
      def give_item_reply_pattern(target, phrases)
        return /(?!)/ if target.to_s.strip.empty?

        name = Regexp.escape(target.to_s)
        said = phrases.map { |phrase| Regexp.escape(phrase) }.join('|')
        /^(?:(?i:an?|the)\s+(?:[\w'-]+\s+)?)?(?:[A-Z][\w'-]*\s+){0,2}(?i:#{name})\b[^"]*"[^"]*(?i:#{said})/
      end
      private_class_method :give_item_reply_pattern

      ACCEPT_SUCCESS_PATTERN = /You accept (?<name>\w+)'s offer and are now holding/.freeze

      # Accepts a pending item offer from another player.
      #
      # @return [String, false] name of the person whose offer was accepted,
      #   or false if no offer pending or hands full
      #
      # @see .give_item?
      def accept_item?
        result = DRC.bput("accept", ACCEPT_SUCCESS_PATTERN, "You have no offers", "Both of your hands are full", "would push you over your item limit")
        match = result&.match(ACCEPT_SUCCESS_PATTERN)
        match ? match[:name] : false
      end

      #########################################
      # GEM POUCH HANDLING ROUTINES
      #########################################

      # Most worn gem pouch ids {note_gem_pouch_tied} keeps; the oldest goes first.
      TIED_GEM_POUCH_IDS_MAX = 64
      TIED_GEM_POUCH_LOCK = Mutex.new

      # Checks if a gem pouch is already attached to the belt.
      #
      # Uses INV BELT to inspect belt contents and matches against
      # the pouch adjective and noun.
      #
      # @param gem_pouch_adjective [String] pouch adjective (e.g., "black")
      # @param gem_pouch_noun [String] pouch noun (e.g., "pouch")
      # @return [Boolean] true if a matching pouch is found on the belt
      # @api private
      def check_belt_for_pouch?(gem_pouch_adjective, gem_pouch_noun)
        belt_contents = Lich::Util.issue_command(
          "inv belt",
          INV_BELT_START_PATTERN,
          INV_BELT_END_PATTERN,
          timeout: 3,
          silent: true,
          quiet: true,
          usexml: false,
          include_end: false
        )

        return false if belt_contents.nil? || belt_contents.empty?

        pouch_pattern = /#{gem_pouch_adjective}.*gem.*#{gem_pouch_noun}/i
        belt_contents.any? { |line| line.match?(pouch_pattern) }
      end

      # The worn gem pouch, as "#<id>", so FILL, TIE and REMOVE reach that
      # pouch and no other: "my soft pouch" can mean a spare soft pouch in a
      # hand. Reads the worn-items list ({GameObj.inv}) only; sends no game
      # command.
      #
      # A worn item matches when its noun is the pouch noun and the
      # adjective's words are words of its name, so "soft" and "pouch" match
      # "a soft gem pouch" (the rule {.item_named?} uses for held items).
      # When several worn items match, only those with "gem" in the name are
      # kept. Exactly one left gives its id; none, several, or no worn list
      # gives the name, as before.
      #
      # @param gem_pouch_adjective [String, nil] pouch adjective (e.g., "soft")
      # @param gem_pouch_noun [String] pouch noun (e.g., "pouch")
      # @param except [String, Integer, Array, nil] ids never returned (e.g.
      #   a pouch just removed)
      # @return [String] "#<id>", or "<adjective> <noun>"
      #
      # @example Worn "a soft gem pouch" 107578306
      #   DRCI.gem_pouch_ref('soft', 'pouch') #=> "#107578306"
      # @api private
      def gem_pouch_ref(gem_pouch_adjective, gem_pouch_noun, except: nil)
        name = "#{gem_pouch_adjective} #{gem_pouch_noun}"
        skip = held_except(except)
        worn = Array(GameObj.inv).select do |obj|
          id = held_obj_id(obj)
          id && !skip.include?(id) && held_obj_matches?(obj, name.strip)
        end
        if worn.size > 1
          gem = worn.select { |obj| obj.name.to_s.match?(/(?<![\w'-])gem(?![\w'-])/i) }
          worn = gem if gem.size == 1
        end
        worn.size == 1 ? "##{held_obj_id(worn.first)}" : name
      end

      # The container to FILL a gem pouch from. A held item comes first, as
      # "my <name>" reaches it first in game: the one held item the name
      # matches ({.held_id} rule) gives its "#<id>", and two held matches
      # give the name unchanged (taskmaster fills from the reward "sack" in
      # hand, and pick from the box in hand, even with a sack or crate
      # worn). With nothing held matching, "#<id>" when exactly one worn item
      # is it ({.worn_ref}). "adj.noun" names ("traveler's.pack") are looked
      # up as "traveler's pack". Any other name, "my ..." or "#..." comes
      # back unchanged. Sends no game command.
      #
      # @param source_container [String, nil] container name
      # @return [String, nil]
      #
      # @example Right hand "woven sack" 888, worn "coarse burlap sack" 555
      #   DRCI.gem_source_ref('sack') #=> "#888"
      # @api private
      def gem_source_ref(source_container)
        return source_container unless source_container.is_a?(String)
        return source_container if source_container.strip.match?(/\A(my |#)/i)

        name = source_container.tr('.', ' ').strip
        held = matching_held_ids([], name)
        return held.size == 1 ? "##{held.first}" : source_container unless held.empty?

        ref = worn_ref(name)
        ref.to_s.start_with?('#') ? ref : source_container
      end

      # Records that the worn gem pouch with this id is tied off. Tying can't
      # be undone, so a pouch known tied is never sent another TIE after a
      # fill ({.fill_gem_pouch_with_container}). Only "#<id>" refs are kept:
      # a name can mean another pouch next time.
      #
      # @param ref [String, nil] "#<id>" (anything else is ignored)
      # @return [void]
      # @api private
      def note_gem_pouch_tied(ref)
        id = ref.to_s[ITEM_ID_REF_PATTERN, 1]
        return unless id

        TIED_GEM_POUCH_LOCK.synchronize do
          @tied_gem_pouch_ids ||= []
          @tied_gem_pouch_ids.delete(id)
          @tied_gem_pouch_ids << id
          @tied_gem_pouch_ids.shift while @tied_gem_pouch_ids.size > TIED_GEM_POUCH_IDS_MAX
        end
      end

      # Whether {.note_gem_pouch_tied} recorded this pouch as tied.
      #
      # @param ref [String, nil] "#<id>"; a name is never known tied
      # @return [Boolean]
      # @api private
      def gem_pouch_tied?(ref)
        id = ref.to_s[ITEM_ID_REF_PATTERN, 1]
        return false unless id

        TIED_GEM_POUCH_LOCK.synchronize { Array(@tied_gem_pouch_ids).include?(id) }
      end

      # Forgets every pouch {.note_gem_pouch_tied} recorded.
      #
      # @return [void]
      # @api private
      def clear_tied_gem_pouches
        TIED_GEM_POUCH_LOCK.synchronize { @tied_gem_pouch_ids = [] }
      end

      # Ties the worn gem pouch, by id when the worn list shows it
      # ({.gem_pouch_ref}), and remembers a tied one
      # ({.note_gem_pouch_tied}).
      #
      # @param gem_pouch_adjective [String] pouch adjective (e.g., "black")
      # @param gem_pouch_noun [String] pouch noun (e.g., "pouch")
      # @return [Boolean] true if tied successfully or already tied
      # @api private
      def tie_gem_pouch?(gem_pouch_adjective, gem_pouch_noun)
        pouch = gem_pouch_ref(gem_pouch_adjective, gem_pouch_noun)
        tied = tie_item?(pouch)
        note_gem_pouch_tied(pouch) if tied
        tied
      end

      # Warns only on a real failure: an empty pouch can't be tied off, and
      # stays silent as it always has.
      #
      # @deprecated Use {.tie_gem_pouch?} instead for boolean return value.
      # @param gem_pouch_adjective [String] pouch adjective (e.g., "black")
      # @param gem_pouch_noun [String] pouch noun (e.g., "pouch")
      # @return [void]
      def tie_gem_pouch(gem_pouch_adjective, gem_pouch_noun)
        pouch = gem_pouch_ref(gem_pouch_adjective, gem_pouch_noun)
        result = tie_item_result(pouch)
        note_gem_pouch_tied(pouch) if %i[tied already_tied].include?(result)
        if result == :failed
          Lich::Messaging.msg("bold", "DRCI: Failed to tie #{gem_pouch_adjective} #{gem_pouch_noun}.")
        end
      end

      # Removes the current gem pouch and stows it in a container: by id when
      # the worn list shows it ({.gem_pouch_ref}), so the put takes the pouch
      # just removed and not another of the same name.
      #
      # @param gem_pouch_adjective [String] pouch adjective (e.g., "black")
      # @param gem_pouch_noun [String] pouch noun (e.g., "pouch")
      # @param full_pouch_container [String, nil] container for the full pouch, or nil for default
      # @return [Boolean] true if removed and stowed successfully
      # @api private
      def remove_and_stow_pouch?(gem_pouch_adjective, gem_pouch_noun, full_pouch_container = nil)
        pouch = gem_pouch_ref(gem_pouch_adjective, gem_pouch_noun)
        unless remove_item?(pouch)
          Lich::Messaging.msg("bold", "DRCI: Unable to remove existing pouch.")
          return false
        end
        put_away_item?(pouch, full_pouch_container) || stow_item?(pouch)
      end

      # Swaps a full gem pouch for a spare one.
      #
      # Removes and stows the current pouch, then checks the belt for
      # an existing spare before getting one from the spare container.
      # Each pouch goes by id when the worn list or the hands show it: the
      # belt spare (never the pouch just removed), and the spare from the
      # container once it is in hand. The spare is got from its container by
      # name, which has no id to go by.
      #
      # @param gem_pouch_adjective [String] pouch adjective (e.g., "black")
      # @param gem_pouch_noun [String] pouch noun (e.g., "pouch")
      # @param full_pouch_container [String, nil] container for the full pouch
      # @param spare_gem_pouch_container [String, nil] container holding spare pouches
      # @param should_tie_gem_pouches [Boolean] whether to tie the new pouch
      # @return [Boolean] true if swap completed successfully
      def swap_out_full_gempouch?(gem_pouch_adjective, gem_pouch_noun, full_pouch_container = nil, spare_gem_pouch_container = nil, should_tie_gem_pouches = false)
        unless DRC.left_hand.nil? || DRC.right_hand.nil?
          Lich::Messaging.msg("bold", "DRCI: No free hand. Not swapping pouches now.")
          return false
        end

        full_pouch = gem_pouch_ref(gem_pouch_adjective, gem_pouch_noun)
        unless remove_and_stow_pouch?(gem_pouch_adjective, gem_pouch_noun, full_pouch_container)
          Lich::Messaging.msg("bold", "DRCI: Remove and stow pouch routine failed.")
          return false
        end

        pouch = "#{gem_pouch_adjective} #{gem_pouch_noun}"
        removed = full_pouch.start_with?('#') ? full_pouch : nil

        # Check if there's already another pouch on the belt before getting from spare container
        if check_belt_for_pouch?(gem_pouch_adjective, gem_pouch_noun)
          Lich::Messaging.msg("plain", "DRCI: Found existing #{pouch} on belt, using that.")
          new_pouch = gem_pouch_ref(gem_pouch_adjective, gem_pouch_noun, except: removed)
          unless untie_item?(new_pouch)
            Lich::Messaging.msg("bold", "DRCI: Could not untie existing pouch on belt.")
            return false
          end
        elsif !get_item?(pouch, spare_gem_pouch_container)
          Lich::Messaging.msg("bold", "DRCI: No spare pouch found in #{spare_gem_pouch_container || 'default container'}.")
          return false
        end

        held = held_id(pouch.strip, except: removed)
        new_pouch = held ? "##{held}" : (new_pouch || pouch)
        unless wear_item?(new_pouch)
          Lich::Messaging.msg("bold", "DRCI: Could not wear new pouch.")
          return false
        end

        # A fresh pouch is usually empty, and an empty pouch can't be tied off
        # yet -- that is expected, not a failure.
        if should_tie_gem_pouches
          result = tie_item_result(new_pouch)
          note_gem_pouch_tied(new_pouch) if %i[tied already_tied].include?(result)
          Lich::Messaging.msg("bold", "DRCI: Could not tie new pouch.") if result == :failed
          # Not a fatal error - pouch is worn, just not tied
        end

        true
      end

      # Fills a gem pouch from a source container.
      #
      # The worn gem pouch and a worn source container are named by id when
      # the worn list shows them ({.gem_pouch_ref}, {.gem_source_ref}), else
      # by name as before; a source held in a hand comes before a worn one.
      # Handles full pouches by swapping them out for spares via
      # {.swap_out_full_gempouch?}. Handles untied pouches by tying them when
      # requested, after any fill (one that found no gems too), and only a
      # pouch not already known to be tied ({.gem_pouch_tied?}).
      #
      # @param gem_pouch_adjective [String] pouch adjective (e.g., "black")
      # @param gem_pouch_noun [String] pouch noun (e.g., "pouch")
      # @param source_container [String] container holding gems to transfer
      # @param full_pouch_container [String, nil] container for full pouches
      # @param spare_gem_pouch_container [String, nil] container holding spare pouches
      # @param should_tie_gem_pouches [Boolean] whether to tie pouches after filling
      # @param retries [Integer] remaining retry attempts before giving up (default 10)
      # @return [void]
      # @note Sends FILL commands and registers a Flags key of its own, named
      #   {FILL_POUCH_FULL_FLAG_PREFIX} plus a random suffix, for the length of
      #   the call, deleting it when the call ends, including on an error.
      #   Flags other scripts registered, such as one named 'pouch-full', and
      #   the flag of another call running at the same time are left alone.
      #
      # @example
      #   DRCI.fill_gem_pouch_with_container("black", "pouch", "lootbag",
      #     "backpack", "trunk", true)
      def fill_gem_pouch_with_container(gem_pouch_adjective, gem_pouch_noun, source_container, full_pouch_container = nil, spare_gem_pouch_container = nil, should_tie_gem_pouches = false, retries: 10)
        if retries <= 0
          Lich::Messaging.msg("bold", "DRCI: fill_gem_pouch_with_container exceeded max retries")
          return
        end

        full_flag = "#{FILL_POUCH_FULL_FLAG_PREFIX}-#{SecureRandom.hex(4)}"
        Flags.add(full_flag, FILL_POUCH_FULL_PATTERN)
        begin
          pouch = gem_pouch_ref(gem_pouch_adjective, gem_pouch_noun)
          result = DRC.bput(
            "fill #{item_ref(pouch)} with #{item_ref(gem_source_ref(source_container))}",
            *FILL_POUCH_SUCCESS_PATTERNS,
            FILL_POUCH_FULL_PATTERN,
            *FILL_POUCH_NEEDS_TIE_PATTERNS,
            *FILL_POUCH_FAILURE_PATTERNS
          )

          case result
          when *FILL_POUCH_FAILURE_PATTERNS
            Lich::Messaging.msg("bold", "DRCI: Fill failed - #{result}")
            return
          when *FILL_POUCH_NEEDS_TIE_PATTERNS
            # Pouch needs to be tied before more gems can be added
            if should_tie_gem_pouches
              # Tie the pouch and retry
              unless tie_gem_pouch?(gem_pouch_adjective, gem_pouch_noun)
                Lich::Messaging.msg("bold", "DRCI: Could not tie #{gem_pouch_adjective} #{gem_pouch_noun}.")
                return
              end
              return fill_gem_pouch_with_container(gem_pouch_adjective, gem_pouch_noun, source_container, full_pouch_container, spare_gem_pouch_container, should_tie_gem_pouches, retries: retries - 1)
            else
              # Treat as full - swap out the pouch
              unless swap_out_full_gempouch?(gem_pouch_adjective, gem_pouch_noun, full_pouch_container, spare_gem_pouch_container, should_tie_gem_pouches)
                Lich::Messaging.msg("bold", "DRCI: Could not swap gem pouches.")
                return
              end
              return fill_gem_pouch_with_container(gem_pouch_adjective, gem_pouch_noun, source_container, full_pouch_container, spare_gem_pouch_container, should_tie_gem_pouches, retries: retries - 1)
            end
          when FILL_POUCH_FULL_PATTERN
            # Pouch is full, swap it out
            unless swap_out_full_gempouch?(gem_pouch_adjective, gem_pouch_noun, full_pouch_container, spare_gem_pouch_container, should_tie_gem_pouches)
              Lich::Messaging.msg("bold", "DRCI: Could not swap gem pouches.")
              return
            end
            return fill_gem_pouch_with_container(gem_pouch_adjective, gem_pouch_noun, source_container, full_pouch_container, spare_gem_pouch_container, should_tie_gem_pouches, retries: retries - 1)
          end

          # Check flag for mid-fill full pouch (when pouch fills up during the fill operation)
          if Flags[full_flag]
            Flags.reset(full_flag)
            unless swap_out_full_gempouch?(gem_pouch_adjective, gem_pouch_noun, full_pouch_container, spare_gem_pouch_container, should_tie_gem_pouches)
              Lich::Messaging.msg("bold", "DRCI: Could not swap gem pouches.")
              return
            end
            return fill_gem_pouch_with_container(gem_pouch_adjective, gem_pouch_noun, source_container, full_pouch_container, spare_gem_pouch_container, should_tie_gem_pouches, retries: retries - 1)
          end

          # Optionally tie the pouch, unless it is already known to be tied
          # (tying can't be undone). A fill that found no gems still ties:
          # pick asks for tying on its first fill only, and an untied pouch
          # that already holds gems must not be left for "You'd better tie
          # it up" to swap with tying off.
          if should_tie_gem_pouches && !gem_pouch_tied?(pouch)
            tie_gem_pouch?(gem_pouch_adjective, gem_pouch_noun)
          end
        ensure
          Flags.delete(full_flag)
        end
      end

      private_class_method :gem_pouch_ref, :gem_source_ref, :note_gem_pouch_tied, :gem_pouch_tied?
    end
  end
end
