# frozen_string_literal: true

module Lich
  module Main
    # The command-line flags that link Lich into the Simutronics launcher
    # (SGE) and .sal files, or undo that. They are deprecated and will be
    # removed: logging in from Lich, or launching Lich from Saga, has made
    # the linking unnecessary (issue #2388).
    module LegacyLinkFlags
      # The deprecated flags, matched exactly as ArgvOptions matches them.
      FLAGS = %w[
        --link-to-sge --unlink-from-sge --link-to-sal --unlink-from-sal --install --uninstall
      ].freeze
      # Where the removal is discussed.
      ISSUE_URL = 'https://github.com/elanthia-online/lich-5/issues/2388'

      # @param arg [String] one command-line argument
      # @return [Boolean] whether +arg+ is one of the deprecated flags
      def self.deprecated?(arg)
        FLAGS.include?(arg)
      end

      # @param flag [String] one of FLAGS
      # @return [String] the warning for +flag+
      def self.deprecation_message(flag)
        "warning: #{flag} is deprecated and will be removed in a future Lich release. " \
          'Lich no longer needs to be linked into the Simutronics launcher (SGE) or .sal files: ' \
          'log in from the Lich login window, or launch Lich from Saga. ' \
          'To undo an earlier link, run Lich once with --uninstall before that release. ' \
          "See #{ISSUE_URL}"
      end

      # Writes the deprecation warning for +arg+ to the Lich log, and to
      # stdout when that is a terminal (as the flags report their result).
      # Does nothing for any other argument.
      #
      # @param arg [String] one command-line argument
      # @param out [IO] where a terminal user sees the warning
      # @return [Boolean] whether a warning was written
      def self.warn_if_deprecated(arg, out: $stdout)
        return false unless deprecated?(arg)

        message = deprecation_message(arg)
        Lich.log(message)
        out.puts(message) if out.isatty
        true
      end

      # The registry values a link writes, under HKEY_LOCAL_MACHINE (32-bit
      # view): each holds the launcher's own entry that Lich replaced, and is
      # empty or absent when that link is not in place. --link-to-sge writes
      # the first, --link-to-sal the second.
      LINK_VALUES = [
        ['Software\\Simutronics\\Launcher', 'RealDirectory'],
        ['Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command', 'RealCommand']
      ].freeze
      # The lich_settings row holding the Lich version that last showed the
      # link notice in a dialog or on the terminal.
      NOTICE_SETTING = 'legacy_link_notice_version'

      # The notice for someone whose SGE or .sal files still start Lich.
      #
      # @return [String]
      def self.linked_message
        'warning: Lich is linked into the Simutronics launcher (SGE) or .sal files. ' \
          'Lich no longer needs that link, and a future Lich release removes the flags that undo it. ' \
          'To undo it, run Lich once with --uninstall before that release. ' \
          'Until you do, the link keeps working, but if Lich is later moved or deleted, ' \
          'SGE and .sal files will point at a Lich that is gone. ' \
          "See #{ISSUE_URL}"
      end

      # Tells a player who linked Lich long ago, and never types one of the
      # flags, to unlink while --uninstall still exists. Runs only when Lich
      # was started from a launch file, the one way a link starts Lich.
      #
      # The notice goes to the Lich log on every such start, and once per
      # Lich version to a dialog on Windows, or to the terminal elsewhere: a
      # start from SGE or a .sal file has no terminal, and a dialog on every
      # start would get in the way.
      #
      # A headless start (--without-frontend, a detachable client port, as
      # Saga's temporary .sal starts use, or --pipe) gets the log line only.
      # The dialog is modal and comes before the detachable listener or the
      # pipe starts, so it would hold the start until someone clicked it.
      # So does a start where the notice cannot appear (not Windows and no
      # terminal, as with a launcher start under Wine): it stores no version,
      # so the next start that can show it still does. Otherwise the
      # version is stored before the dialog shows, so a Lich killed while it
      # is up does not block the next start with it again.
      #
      # @param argv_options [Hash] parsed options; reads +:sal+,
      #   +:detachable_client_port+ and +:pipe+
      # @param argv [Array<String>] the command line, for --without-frontend
      # @return [Boolean] whether a link was found and the notice written
      def self.notice_if_linked(argv_options, argv: ARGV)
        return false unless argv_options[:sal]
        return false unless linked?

        message = linked_message
        Lich.log(message)
        unless headless?(argv_options, argv) || !dialog_possible? || notice_shown_for?(LICH_VERSION)
          remember_notice(LICH_VERSION)
          show_notice(message)
        end
        true
      rescue StandardError => e
        Lich.log("error: could not check for an SGE or .sal link: #{e.class}: #{e.message}")
        false
      end

      # @param argv_options [Hash] parsed options
      # @param argv [Array<String>] the command line
      # @return [Boolean] whether nobody is there to click a dialog: no
      #   frontend, a detachable client port a launcher will connect to, or
      #   a pipe client waiting for the game stream
      # @api private
      def self.headless?(argv_options, argv)
        argv.include?('--without-frontend') ||
          !argv_options[:detachable_client_port].nil? ||
          argv_options[:pipe] == true
      end
      private_class_method :headless?

      # Whether the notice can reach someone: the native box on Windows, or
      # stdout when that is a terminal. Off Windows, Lich.msgbox writes a
      # warning to stderr only, which init.rb sends to the debug log, so it
      # cannot show the notice there. Keep in step with show_notice.
      #
      # @param out [IO] the stdout show_notice would print to
      # @return [Boolean]
      # @api private
      def self.dialog_possible?(out: $stdout)
        Lich.windows? || out.isatty
      end
      private_class_method :dialog_possible?

      # Shows the notice: the native message box on Windows, and stdout off
      # Windows (dialog_possible? has checked that it is a terminal).
      #
      # @param message [String]
      # @param out [IO]
      # @return [void]
      # @api private
      def self.show_notice(message, out: $stdout)
        if Lich.windows?
          Lich.msgbox(message: message, icon: :warning)
        else
          out.puts(message)
        end
      end
      private_class_method :show_notice

      # @return [Boolean] whether either link is in place
      def self.linked?
        LINK_VALUES.any? do |key, value|
          data = read_link_value(key, value)
          data.is_a?(String) && !data.empty?
        end
      end

      # @param key [String] the subkey of HKEY_LOCAL_MACHINE
      # @param value [String] the value name
      # @return [String, false, nil] the data; nil or false when it is absent
      #   or this platform has no registry
      # @api private
      def self.read_link_value(key, value)
        if Lich.windows?
          require_relative '../common/windows_registry'
          Lich::Common::WindowsRegistry.read_string(key, value, view: 32)
        elsif defined?(::Wine)
          ::Wine.registry_gets("HKEY_LOCAL_MACHINE\\#{key}\\#{value}")
        end
      end
      private_class_method :read_link_value

      # @param version [String] a Lich version
      # @return [Boolean] whether that version already showed the dialog
      # @api private
      def self.notice_shown_for?(version)
        Lich.db.get_first_value("SELECT value FROM lich_settings WHERE name='#{NOTICE_SETTING}';") == version
      end
      private_class_method :notice_shown_for?

      # @param version [String] the Lich version that showed the dialog
      # @return [void]
      # @api private
      def self.remember_notice(version)
        Lich.db.execute("INSERT OR REPLACE INTO lich_settings(name,value) values('#{NOTICE_SETTING}',?);", [version.to_s.encode('UTF-8')])
      end
      private_class_method :remember_notice
    end
  end
end
