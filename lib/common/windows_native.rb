# frozen_string_literal: true

module Lich
  module Common
    # Native Windows calls Lich makes without GTK or a console: the message
    # box Lich.msgbox shows when Lich runs under rubyw or with --no-gtk.
    #
    # The user32 binding loads on first use, so requiring this file on any
    # platform is safe; only calling it needs Windows. It replaces the
    # MessageBox binding in the Lich 4 Win32 module in lib/init.rb, which
    # issue #2388 retires. It does not depend on init.rb having run, so it
    # also serves messages shown before init.rb defines that module.
    #
    # The bindings use the wide-character (W) functions, so text outside the
    # ANSI code page (an accented user name in a path, say) shows as written.
    module WindowsNative
      # MessageBox +uType+ button flags (MB_OK, MB_OKCANCEL, MB_YESNO).
      BUTTONS = { ok: 0x00, ok_cancel: 0x01, yes_no: 0x04 }.freeze
      # MessageBox +uType+ icon flags (MB_ICONERROR, MB_ICONQUESTION,
      # MB_ICONWARNING).
      ICONS = { error: 0x10, question: 0x20, warning: 0x30 }.freeze
      # MessageBox return codes (IDOK, IDCANCEL, IDYES, IDNO) as the
      # symbols Lich.msgbox returns.
      RESPONSES = { 1 => :ok, 2 => :cancel, 6 => :yes, 7 => :no }.freeze

      # Shows a modal message box and waits for the user to close it.
      #
      # @param message [#to_s] the text in the box
      # @param title [#to_s] the window caption
      # @param buttons [Symbol, nil] +:ok+, +:ok_cancel+ or +:yes_no+; anything
      #   else shows OK alone
      # @param icon [Symbol, nil] +:error+, +:question+ or +:warning+; anything
      #   else shows no icon
      # @return [Symbol, nil] +:ok+, +:cancel+, +:yes+ or +:no+ for the button
      #   pressed, or nil when MessageBox reports anything else (0 on failure)
      # @raise [Fiddle::DLError] when user32 cannot be bound (not Windows)
      def self.message_box(message:, title:, buttons: :ok, icon: nil)
        type = BUTTONS.fetch(buttons, BUTTONS[:ok]) | ICONS.fetch(icon, 0)
        RESPONSES[user32.MessageBoxW(nil, wide(message), wide(title), type)]
      end

      # Converts text to the NUL-terminated UTF-16LE string the W functions
      # take. Characters that cannot be converted become U+FFFD.
      #
      # @param text [#to_s, nil]
      # @return [String, nil] UTF-16LE bytes ending in a NUL character, or
      #   nil (a NULL pointer) for nil
      def self.wide(text)
        return nil if text.nil?

        "#{text}\0".encode(Encoding::UTF_16LE, invalid: :replace, undef: :replace)
      end

      # The user32 binding, created on first use.
      #
      # @return [Module] a Fiddle::Importer module answering +MessageBoxW+
      # @api private
      def self.user32
        library('user32', 'int MessageBoxW(void*, void*, void*, int)')
      end
      private_class_method :user32

      # A Fiddle::Importer module for one DLL function, created on first use
      # and kept. The functions are stdcall, which matters only to 32-bit
      # Ruby.
      #
      # @param dll [String] the DLL to load
      # @param signature [String] the C signature of the function to bind
      # @return [Module]
      # @raise [Fiddle::DLError] when the DLL or function cannot be bound
      # @api private
      def self.library(dll, signature)
        (@libraries ||= {})[dll] ||= begin
          require 'fiddle'
          require 'fiddle/import'
          Module.new do
            extend Fiddle::Importer
            dlload dll
            extern signature, :stdcall
          end
        end
      end
      private_class_method :library
    end
  end
end
