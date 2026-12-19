# frozen_string_literal: true

module Lich
  module WebUI
    module Contract
      FACILITIES = {
        accelerators: {
          shape: array(record(
                         keys: property(SHORT, required: true), target: property(CID, required: true),
                         event: property(IDENT, required: true)
                       ), max: BOUNDS[:collection]), scope: :shared,
        },
        geometry: {
          shape: record(
            width: property(GEOMETRY), height: property(GEOMETRY),
            x: property(GEOMETRY), y: property(GEOMETRY)
          ), scope: :viewer,
        },
        notify: {
          shape: record(
            text: property(BODY, required: true), level: property(enum(:info, :warn, :error), required: true)
          ), scope: :transient,
        },
        focus: { shape: CID, scope: :viewer },
        focus_revision: { shape: integer(min: 1, max: 2_147_483_647), scope: :viewer },
        # The text box a primary click returns the focus to when the click leaves
        # nothing typeable focused (story text, empty space, a plain button, a
        # composite), and when the window regains focus with nothing focused.
        # Selected text and an open menu, popover or dialog keep theirs. So does
        # a listbox option that has the focus: one reached by keyboard, or one
        # clicked in a browser that focuses a button on a click. Where a click
        # leaves the focus on the page (WebKit on Windows and macOS), it goes to
        # the text box.
        focus_home: { shape: CID, scope: :viewer },
        announce: {
          shape: record(
            text: property(BODY, required: true),
            politeness: property(enum(:polite, :assertive), required: true)
          ), scope: :viewer,
        },
        presentation: {
          shape: PRESENTATION, scope: :viewer,
        },
        # Keys the page takes for itself (macros), matched by KeyboardEvent.code and
        # the exact modifier state: shift 1, meta 2, ctrl 4, alt 8. A matching
        # keydown is sent as the page's keymap event. numlock: also take numpad
        # digits while NumLock is on; in_text: also take an unmodified key in a text
        # field; pass: send the event but keep the key's own handling.
        keymap: {
          shape: array(record(
                         code: property(SHORT, required: true),
                         state: property(integer(min: 0, max: 15), required: true),
                         numlock: property(BOOL), in_text: property(BOOL), pass: property(BOOL)
                       ), max: BOUNDS[:collection]), scope: :shared,
        },
        # Caret offset applied when the focus facility moves focus into a text field.
        # Requires focus and focus_revision: the caret is placed once per revision.
        focus_caret: { shape: integer(min: 0, max: 65_536), scope: :viewer },
      }.freeze

      POINTER_EVENT = event(record(
                              x: property(GEOMETRY, required: true), y: property(GEOMETRY, required: true),
                              button: property(integer(min: 1, max: 3), required: true),
                              time: property(integer(min: 0), required: true),
                              state: property(integer(min: 0, max: 13), required: true),
                              click_count: property(integer(min: 1, max: 2))
                            ), lifecycle: true).freeze

      PAGE_LIFECYCLE_EVENTS = {
        pointer_press: POINTER_EVENT,
        key_press: event(record(keyval: property(integer(min: 0, max: 0x10ffff), required: true),
                                state: property(integer(min: 0, max: 13), required: true)), ordered: true),
        key_release: event(record(keyval: property(integer(min: 0, max: 0x10ffff), required: true),
                                  state: property(integer(min: 0, max: 13), required: true)), ordered: true),
        window_state: event(record(minimized: property(BOOL, required: true)), lifecycle: true),
        # A key listed in the keymap facility was pressed.
        keymap: event(record(code: property(SHORT, required: true),
                             state: property(integer(min: 0, max: 15), required: true)), ordered: true),
        # Measured host geometry is notification data, not a form submission.
        configure: event(record(
                           width: property(integer(min: 0, max: 65_536), required: true),
                           height: property(integer(min: 0, max: 65_536), required: true),
                           position: property(array(integer(min: -65_536, max: 65_536), min: 2, max: 2), required: true),
                           monitors: property(record(
                                                source: property(enum(:native, :browser, :unavailable), required: true),
                                                screens: property(array(record(
                                                                          x: property(GEOMETRY, required: true), y: property(GEOMETRY, required: true),
                                                                          width: property(integer(min: 1, max: 65_536), required: true),
                                                                          height: property(integer(min: 1, max: 65_536), required: true),
                                                                          primary: property(BOOL, required: true), active: property(BOOL, required: true)
                                                                        ), max: 32), required: true)
                                              ))
                         )),
        close: event(record(reason: property(enum(:user, :owner, :timeout), required: true)), terminal: true, lifecycle: true),
        attach: event(nil, lifecycle: true),
        detach: event(nil, lifecycle: true),
      }.freeze
    end
  end
end
