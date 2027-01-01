# frozen_string_literal: true

# Stance: read and set the character's combat stance.
#
# Lich has always been able to read stance (Char.stance, Char.percent_stance)
# but every script that needs to set one carries its own copy of the same
# send-and-confirm sequence. Spell#cast had one, bigshot has one, ebounty,
# eloot and ecleanse each have one. This module is that sequence, once.
#
#   Stance.change('defensive')            # send, wait for the game to confirm
#   Stance.change(:off)                   # prefixes and symbols are fine
#   Stance.change(80)                     # perfect stance when Stance Perfection is known,
#                                         # otherwise the band it falls in (guarded)
#   Stance.change('guarded', wait: false) # fire and forget through fput
#   Stance.change('offensive', force: true) # send even if already offensive
#   Stance.safest                         # 'guarded' during cast roundtime, else 'defensive'
#
# change returns true when the character is in the requested stance (or already
# was), false when the game refused (cast roundtime, unable to change, dead) or
# the stance had not changed when the timeout ran out. An unrecognised stance
# raises ArgumentError; that is a caller bug, not a game state.
#
# The wait ends when the stance bar (pbarStance, read through Char.stance /
# Char.percent_stance) shows the target, or on a known refusal line. The
# server sends the bar update ahead of the reply text, so weapons with their
# own stance messages (which no pattern can list) still confirm at once
# instead of waiting out the timeout. It sends the bar twice: the combat-dialog
# copy on a line of its own, then the stance-dialog copy ahead of the text on
# the next line. So the bar can end the wait before the reply text has been
# read, and an acceptance line is only waited for when the bar cannot move
# (forced while already in the stance).
module Lich
  module Gemstone
    module Stance
      NAMES = %w[offensive advance forward neutral guarded defensive].freeze

      # Percent-of-defense band each named stance occupies. The game reports
      # stance_value as a 0..100 number; checkstance has always used these
      # ranges to decide which name a value belongs to.
      BANDS = {
        'offensive' => (0..0),
        'advance'   => (1..20),
        'forward'   => (21..40),
        'neutral'   => (41..60),
        'guarded'   => (61..80),
        'defensive' => (81..100),
      }.freeze

      # The lines that mean the stance change took effect. The last one is the
      # reply to cman stance N (Stance Perfection); the game sends it again,
      # with no stance bar update, when the character is already at N.
      ACCEPTED = [
        /^You (?:are now in|move into) an? \w+ stance/,
        /^You fall back into an? \w+ stance/,
        /^You are now using \d+% of your combat skill to defend yourself\./,
      ].freeze

      # The lines that mean the game declined to change stance. The rage line
      # (Frenzy / berserk) ends in the same "You are unable to change your
      # stance." sentence, but not at the start of the line.
      DECLINED = [
        /^You are unable to change your stance\./,
        /^Cast Roundtime in effect/,
        /^Your rage causes you to use all of your skill in an all out attack!/,
      ].freeze

      # Every line the game can answer a stance change with. Shared with
      # Spell#cast, which used to carry its own copy. Derived from ACCEPTED and
      # DECLINED so the set dothistimeout waits on can never drift out of sync
      # with the set change treats as a refusal.
      CONFIRM = Regexp.union(*ACCEPTED, *DECLINED).freeze

      REFUSED = Regexp.union(*DECLINED).freeze

      DEFAULT_TIMEOUT = 3

      # @return [String] current stance name as the game reports it
      def self.current
        Char.stance
      end

      # @return [Integer] current stance as a 0..100 percentage
      def self.value
        Char.percent_stance
      end

      # @return [Boolean] whether Stance Perfection (cman stance N) is trained
      def self.perfection?
        return false unless defined?(Lich::Gemstone::CMan)
        Lich::Gemstone::CMan.known?('stance_perfection')
      rescue StandardError
        false
      end

      # The stance to fall back to when the caller just wants to be safe:
      # defensive, unless a cast roundtime is running, in which case the game
      # will not allow defensive and guarded is the best available.
      #
      # @return [String]
      def self.safest
        checkcastrt > 0 ? 'guarded' : 'defensive'
      end

      # Resolve anything a script might hand us into [name, percent].
      #
      # @param target [String, Symbol, Integer] a stance name, a prefix
      #   (off/adv/for/neu/gua/def), or a multiple of ten from 0 to 100
      # @return [Array(String, Integer|nil)] the band name and, for numeric
      #   targets, the exact percent requested
      # @raise [ArgumentError] when target is not a stance
      def self.normalize(target)
        case target
        when Integer
          normalize_percent(target)
        when Symbol
          normalize(target.to_s)
        when String
          stripped = target.strip.downcase
          return normalize_percent(stripped.to_i) if stripped =~ /\A\d+\z/
          name = NAMES.find { |n| n.start_with?(stripped) } if stripped.length >= 3
          raise ArgumentError, "Stance: unknown stance #{target.inspect}" if name.nil?
          [name, nil]
        else
          raise ArgumentError, "Stance: unknown stance #{target.inspect}"
        end
      end

      # @return [Boolean] whether the character is already in the target stance
      def self.at?(target)
        at_normalized?(*normalize(target))
      end

      # at? for a target that has already been through normalize, so change
      # does not re-parse the same input twice.
      #
      # @param name [String]
      # @param percent [Integer, nil]
      # @return [Boolean]
      def self.at_normalized?(name, percent)
        return value == percent unless percent.nil?
        current.to_s.downcase == name
      end
      private_class_method :at_normalized?

      # Change stance and, by default, wait for the game to confirm.
      #
      # A percent target is only exact when Stance Perfection is known and
      # cman stance N is sent. Without it the command is a plain STANCE, which
      # lands on the band's own value (change(70) sends stance guarded and
      # ends at 80), so both the already-there check and the confirmation
      # check compare the band name instead.
      #
      # @param target [String, Symbol, Integer] see normalize
      # @param wait [Boolean] wait for confirmation (true) or fire through fput (false)
      # @param force [Boolean] send even when already in the target stance
      # @param timeout [Numeric] seconds to wait for confirmation
      # @return [Boolean] true when in the requested stance, false when the game
      #   refused, the stance had not changed by the timeout, or the character
      #   is dead
      def self.change(target, wait: true, force: false, timeout: DEFAULT_TIMEOUT)
        name, percent = normalize(target)
        return false if Status.dead?

        exact = percent if percent && perfection?
        return true if !force && at_normalized?(name, exact)

        command = exact ? "cman stance #{exact}" : "stance #{name}"

        unless wait
          fput command
          return true
        end

        waitrt?
        reached = -> { at_normalized?(name, exact) }
        # Forced while already there, the bar does not move: only the reply
        # text can end the wait, so the state check stays out of it.
        interrupt = reached.call ? nil : reached
        # When the bar can end the wait, only a refusal line may end it too.
        # The bar can end one change before its reply text has been read, and
        # that late text would otherwise confirm the next change, whichever
        # stance it names.
        result = dothistimeout(command, timeout, interrupt ? REFUSED : CONFIRM, interrupt: interrupt)
        return false if result&.match?(REFUSED)
        return true if result

        # The wait ended without a known line: either the stance bar reached
        # the target (a weapon's own stance message), or the timeout ran out.
        reached.call
      end

      # @param percent [Integer]
      # @return [Array(String, Integer)]
      def self.normalize_percent(percent)
        unless percent.is_a?(Integer) && percent.between?(0, 100) && (percent % 10).zero?
          raise ArgumentError, "Stance: percent must be a multiple of ten from 0 to 100, got #{percent.inspect}"
        end
        name = BANDS.find { |_n, range| range.cover?(percent) }.first
        [name, percent]
      end
      private_class_method :normalize_percent
    end
  end
end
