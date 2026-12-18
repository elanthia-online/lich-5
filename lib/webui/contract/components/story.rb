# frozen_string_literal: true

module Lich
  module WebUI
    module Contract
      # A link in a story line: a command to send, or a game object (exist and
      # noun, as the game's <a> links carry them). Clicking it sends the
      # owner a link event; nothing is sent to the game by the browser.
      STORY_LINK = record(
        command: property(string(:input_text)), exist: property(SHORT), noun: property(SHORT), tooltip: property(SHORT)
      ).freeze

      # A run of text and how it looks. A plain string is a run in the
      # window's own colours.
      STORY_SEGMENT = record(
        text: property(string(:log_line), required: true),
        color: property(RGBA), background: property(RGBA),
        bold: property(BOOL), italic: property(BOOL), underline: property(BOOL), mono: property(BOOL),
        link: property(STORY_LINK)
      ).freeze

      # A line: a plain string, or segments with an optional line background
      # and the time it arrived (Unix seconds; shown when timestamps is on).
      STORY_LINE = union(
        string(:log_line),
        record(
          segments: property(array(union(string(:log_line), STORY_SEGMENT), max: BOUNDS[:collection]), required: true),
          background: property(RGBA), time: property(integer(min: 0, max: 4_102_444_800))
        )
      ).freeze

      STORY_LINK_EVENT = record(
        button: property(enum(:primary, :secondary), required: true),
        text: property(string(:log_line), required: true),
        command: property(string(:input_text)), exist: property(SHORT), noun: property(SHORT),
        x: property(GEOMETRY), y: property(GEOMETRY), state: property(integer(min: 0, max: 15))
      ).freeze

      class << self
        private

        # The story component. Its lines are numbered: serial is the number of
        # lines[0] in the whole story, so each viewer appends only the lines it
        # has not shown and keeps up to max_lines of its own scrollback across
        # renders. A new epoch (or a serial that goes back) starts it again.
        # An owner may send only its newest lines: with floor set and the
        # history event bound, a viewer that lacks older ones asks for them.
        # If they do not come within 1.5 seconds, it shows what it has after a
        # gap marker, and an answer that comes later adds only lines newer than
        # the last one shown. The history callback waits its turn on the owner's
        # one callback thread, so a slow callback ahead of it can use up the wait.
        # @return [Hash] base schema keyed by type
        def story_schemas
          {
            story: {
              properties: {
                lines: property(array(STORY_LINE, max: BOUNDS[:log_lines]), required: true),
                serial: property(integer(min: 0, max: 2_147_483_647), default: 0),
                epoch: property(IDENT),
                # The oldest serial the owner could still send. A viewer missing
                # lines between that and serial asks for them with history,
                # no further back than the max_lines it keeps.
                floor: property(integer(min: 0, max: 2_147_483_647)),
                max_lines: property(integer(min: 1, max: BOUNDS[:log_lines]), default: 2000),
                split: property(BOOL, default: true),
                split_at: property(number(min: 0.15, max: 0.85), default: 0.6),
                live_lines: property(integer(min: 1, max: 1000), default: 120),
                timestamps: property(BOOL, default: false),
                keys: property(BOOL, default: true),
                # Typing while nothing takes keys (after selecting story text) goes to
                # the page's focus target (the :focus facility), as Saga sends it to
                # its command line.
                forward_typing: property(BOOL, default: false),
                find: property(BOOL, default: true),
                wrap: property(enum(:word, :word_char, :none), default: 'word'),
                font_family: property(string(:identifier)),
                # The font of mono segments (the game's fixed-width text); unset, Fira Code.
                mono_family: property(string(:identifier)),
                font_size: property(number(min: 6, max: 96)),
                line_height: property(number(min: 1.0, max: 3.0)),
                foreground: property(RGBA), background: property(RGBA),
                link_color: property(RGBA), accent: property(RGBA),
                padding: property(integer(min: 0, max: 64)),
                placeholder: property(BODY),
              },
              children: :none,
              events: {
                link: event(STORY_LINK_EVENT, terminal: true),
                # A viewer lacks the lines from serial from on (it just opened, or
                # missed renders); the owner should send from there. An answer that
                # starts later is taken too, with a gap marker for the rest.
                history: event(record(from: property(integer(min: 0, max: 2_147_483_647), required: true))),
              },
              value: nil,
            },
          }
        end
      end
    end
  end
end
