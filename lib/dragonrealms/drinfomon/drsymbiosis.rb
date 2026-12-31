# frozen_string_literal: true

module Lich
  module DragonRealms
    # Tracks the character's prepared symbiosis from the game's own lines, so
    # that +release symbiosis+ is sent only when it can release a prepared
    # symbiosis and never when it would wipe the memorized research.
    #
    # The game gives +release symbiosis+ two meanings. With a symbiosis
    # prepared it releases it ("You release the Resolve symbiosis."). With none
    # prepared but research memorized it asks to forget the research ("Are you
    # sure you'd like to remove the Resolve symbiosis from your memory?  Repeat
    # this command in 30 seconds to confirm."), and a second +release
    # symbiosis+ inside those 30 seconds wipes it ("You intentionally wipe the
    # Resolve symbiosis from your memory."). A script that releases "just in
    # case" after a failed cast therefore risks the research whenever another
    # script, or the same one a moment earlier, already used or released the
    # symbiosis.
    #
    # DRParser feeds every server line to {.observe}. State is per Lich
    # session and starts unknown: a login does not say whether a symbiosis is
    # prepared.
    module DRSymbiosis
      # Seconds the game waits for the confirming +release symbiosis+ after the
      # forget prompt ("Repeat this command in 30 seconds"), plus a margin for
      # the server's clock and line latency.
      WIPE_CONFIRM_WINDOW = 35

      # Lines that start a game line may carry: tags and whitespace only, so a
      # quoted or relayed copy (speech, ESP, a script echo such as "DRC: > ...")
      # never changes the state.
      LINE_START = /^(?:<[^>]*>|\s)*/.source

      # An apostrophe as the game may send it.
      APOS = "(?:'|&apos;|&#39;)"

      # A symbiosis is now prepared: the reply to +prepare symbiosis+ ("You
      # recall the exact details of the Resolve symbiosis, preparing to
      # integrate it with the next spell you cast.") or to preparing one twice
      # ("But you've already prepared the Resolve symbiosis!").
      PREPARED = /#{LINE_START}(?:You recall the exact details of the .+? symbiosis, preparing to integrate it|But you#{APOS}ve already prepared the .+? symbiosis!)/.freeze

      # PERCEIVE's research line. With a symbiosis prepared the same line goes
      # on "  You are prepared to integrate this symbiosis with the next spell
      # you cast."; without one it ends after "another spell." Logs show the
      # second sentence only ever on the same line.
      PERCEIVE_RESEARCH = /#{LINE_START}You remember a way to combine the weaves of the .+? symbiosis with another spell\./.freeze

      # The second sentence of {PERCEIVE_RESEARCH} when a symbiosis is prepared.
      PERCEIVE_PREPARED = /with another spell\.\s+You are prepared to integrate this symbiosis/.freeze

      # No symbiosis is prepared any more: a cast took it ("Familiar streams of
      # magic blend with the weave of your Rage of the Clans spell and you feel
      # your discipline increase."), it was released ("You release the Resolve
      # symbiosis."), it faded ("You pause for a moment as the details of the
      # Resolve symbiosis fade from your mind."), or there was none to release
      # ("But you haven't prepared a symbiosis!", the reply when no research
      # is memorized either).
      GONE = /#{LINE_START}(?:Familiar streams of magic blend with the weave of your .+ spell|You release the .+? symbiosis\.|You pause for a moment as the details of the .+? symbiosis fade from your mind|But you haven#{APOS}t prepared a symbiosis!)/.freeze

      # The forget prompt: nothing is prepared, and one more +release
      # symbiosis+ within 30 seconds wipes the research.
      WIPE_PROMPT = /#{LINE_START}Are you sure you#{APOS}d like to remove the .+? symbiosis from your memory\?\s+Repeat this command in 30 seconds to confirm/.freeze

      # The research was wiped; the prompt's window is spent.
      WIPED = /#{LINE_START}You intentionally wipe the .+? symbiosis from your memory/.freeze

      @prepared = nil
      @wipe_prompt_at = nil

      class << self
        # Whether a symbiosis is prepared.
        #
        # @return [Boolean, nil] true or false once a game line has said so;
        #   nil while unknown (a new session, or after {.reset!})
        attr_accessor :prepared

        # When the game last asked to confirm forgetting the research.
        #
        # @return [Time, nil] the time of the last {WIPE_PROMPT}, or nil
        attr_accessor :wipe_prompt_at

        # Updates the state from one server line. Lines that say nothing about
        # a symbiosis leave it as it is.
        #
        # @param line [String] one server line (XML tags may still be present)
        # @param now [Time] the time the line arrived
        # @return [void]
        def observe(line, now = Time.now)
          return unless line.include?('symbiosis') || line.include?('Familiar streams')

          if WIPE_PROMPT.match?(line)
            @prepared = false
            @wipe_prompt_at = now
          elsif WIPED.match?(line)
            @prepared = false
            @wipe_prompt_at = nil
          elsif GONE.match?(line)
            @prepared = false
          elsif PREPARED.match?(line)
            @prepared = true
          elsif PERCEIVE_RESEARCH.match?(line)
            @prepared = PERCEIVE_PREPARED.match?(line)
          end
        end

        # Whether +release symbiosis+ would now confirm a pending forget prompt
        # and wipe the research.
        #
        # @param now [Time] the time to judge at
        # @return [Boolean] true within {WIPE_CONFIRM_WINDOW} seconds of a
        #   {WIPE_PROMPT}
        def wipe_armed?(now = Time.now)
          !@wipe_prompt_at.nil? && (now - @wipe_prompt_at) < WIPE_CONFIRM_WINDOW
        end

        # Forgets the state, as at the start of a session.
        #
        # @return [void]
        def reset!
          @prepared = nil
          @wipe_prompt_at = nil
        end
      end
    end
  end
end
