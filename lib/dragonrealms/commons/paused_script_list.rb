# frozen_string_literal: true

module Lich
  module DragonRealms
    module DRC
      # The list {DRC.smart_pause_all} returns: the names of the scripts it
      # paused, which callers have always used as a plain +Array<String>+, and
      # behind them the paused Script objects with the token Script#acquire_pause
      # issued for each pause. {DRC.unpause_all_list} uses those pauses to
      # resume exactly the scripts {DRC.smart_pause_all} paused, and only while
      # each is still in that pause.
      #
      # The pauses travel with the list rather than in module state because
      # {DRC.smart_pause_all} takes no lock: two scripts can each be between
      # their pause and their unpause at once, and each list has to keep its
      # own.
      #
      # How copies and edits behave:
      # - +dup+ and +clone+ keep the pauses.
      # - +map+, +select+, +reject+, +to_a+, +[]+, <tt>+</tt>, <tt>-</tt> and the other
      #   Array methods that build a new array return a plain Array, which
      #   carries no pauses, so {DRC.unpause_all_list} can only match it by
      #   name (best effort).
      # - A script whose name no longer appears in the list (removed in place
      #   with +delete+ or +reject!+) stays paused.
      # - A name appended in place is resumed by name, best effort, as before.
      #
      # @example Pause the other scripts around a task
      #   paused = DRC.smart_pause_all # => ["peer"]
      #   begin
      #     DRC.bput('gesture', 'You gesture')
      #   ensure
      #     DRC.unpause_all_list(paused)
      #   end
      #
      # @see DRC.smart_pause_all
      # @see DRC.unpause_all_list
      class PausedScriptList < Array
        # Wraps what a caller handed to {DRC.unpause_all_list}.
        #
        # @param list [PausedScriptList, Array<String>, nil] the list
        #   {DRC.smart_pause_all} returned, a plain array of script names, or
        #   nil
        # @return [PausedScriptList] +list+ itself when it is one; otherwise a
        #   new list of the same names that carries no pauses (empty for nil)
        def self.coerce(list)
          return list if list.is_a?(PausedScriptList)

          new.concat(Array(list))
        end

        # @param pauses [Hash{Script => Object}] each script paused and the
        #   token Script#acquire_pause returned for it, in the order they were
        #   paused
        def initialize(pauses = {})
          super(pauses.keys.map(&:name))
          @pauses = {}.compare_by_identity.update(pauses).freeze
        end

        # The pauses to undo: each script paused for this list, with its
        # token, whose name is still in the list.
        #
        # @return [Array<Array(Script, Object)>] script/token pairs, in the
        #   order they were paused
        def pauses
          @pauses.select { |script, _token| include?(script.name) }.to_a
        end

        # The names in the list that none of its pauses accounts for: every
        # name when the list carries no pauses, and otherwise only names
        # appended to it by hand. These can only be resumed by name.
        #
        # @return [Array<String>]
        def unclaimed_names
          to_a - @pauses.each_key.map(&:name)
        end
      end
    end
  end
end
