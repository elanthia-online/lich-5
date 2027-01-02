# frozen_string_literal: true

module Lich
  module Main
    # The command-line flags that linked Lich into the Simutronics launcher
    # (SGE) and .sal files, and the ones that undo such a link (issue
    # #2388). Logging in from Lich, or launching Lich from Saga, made the
    # linking unnecessary.
    #
    # - The link flags (--link-to-sge, --link-to-sal, --install) were
    #   deprecated for one release and are now removed. The parser ignores
    #   them like any other unknown argument; this module only says so.
    # - The unlink flags (--unlink-from-sge, --unlink-from-sal, --uninstall)
    #   stay, deprecated, so that a player who linked Lich long ago can still
    #   undo it. They work through win32/registry and the shell's runas
    #   handoff instead of the Lich 4 Win32 bindings.
    # - A launch-file start with a link still in place tells the player to
    #   run --uninstall (notice_if_linked).
    module LegacyLinkFlags
      # The removed link flags, matched exactly as ArgvOptions used to match
      # them.
      REMOVED_FLAGS = %w[--link-to-sge --link-to-sal --install].freeze
      # Where the removal is discussed.
      ISSUE_URL = 'https://github.com/elanthia-online/lich-5/issues/2388'

      # Each link an older Lich could make: the key under HKEY_LOCAL_MACHINE
      # (32-bit view), the value holding the launcher's own entry that Lich
      # replaced (empty or absent when the link is not in place), and where
      # that entry goes back. --link-to-sge made the first, --link-to-sal the
      # second.
      LINKS = {
        sge: {
          key: 'Software\\Simutronics\\Launcher', saved: 'RealDirectory', target: 'Directory', label: 'SGE'
        },
        sal: {
          key: 'Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command', saved: 'RealCommand', target: '',
          label: 'SAL files'
        }
      }.freeze
      # The registry values a link writes, as [key, value name] pairs.
      LINK_VALUES = LINKS.values.map { |link| [link[:key], link[:saved]] }.freeze
      # The deprecated unlink flags and the links each undoes.
      UNLINK_FLAGS = {
        '--unlink-from-sge' => %i[sge],
        '--unlink-from-sal' => %i[sal],
        '--uninstall'       => %i[sge sal]
      }.freeze
      # How long to wait for an elevated copy of Lich to finish unlinking:
      # one deadline for every link the flag names, not one per link.
      ELEVATED_WAIT_SECONDS = 60
      # Added after the flag on the elevated copy's command line, so that a
      # copy refused the write even so fails instead of starting another.
      # The parser never reaches it: the unlink flag before it exits first.
      ELEVATED_MARKER = '--elevated-unlink'
      # The lich_settings row holding the Lich version that last showed the
      # link notice in a dialog or on the terminal.
      NOTICE_SETTING = 'legacy_link_notice_version'

      # @param arg [String] one command-line argument
      # @return [Boolean] whether +arg+ is one of the removed link flags
      def self.removed?(arg)
        REMOVED_FLAGS.include?(arg)
      end

      # @param arg [String] one command-line argument
      # @return [Boolean] whether +arg+ is one of the deprecated unlink flags
      def self.deprecated?(arg)
        UNLINK_FLAGS.key?(arg)
      end

      # @param flag [String] one of REMOVED_FLAGS
      # @return [String] the notice for +flag+
      def self.removal_message(flag)
        "warning: #{flag} has been removed from Lich and did nothing. " \
          'Lich no longer links into the Simutronics launcher (SGE) or .sal files: ' \
          'log in from the Lich login window, or launch Lich from Saga. ' \
          'A link made by an older Lich keeps working while Lich stays where it is; ' \
          'to undo it, run Lich once with --uninstall. ' \
          "See #{ISSUE_URL}"
      end

      # @param flag [String] one of the UNLINK_FLAGS keys
      # @return [String] the warning for +flag+
      def self.deprecation_message(flag)
        "warning: #{flag} is deprecated and will be removed in a future Lich release. " \
          'It still undoes a link into the Simutronics launcher (SGE) or .sal files made by an older Lich. ' \
          'Lich no longer links: log in from the Lich login window, or launch Lich from Saga. ' \
          "See #{ISSUE_URL}"
      end

      # Writes the removal notice for +arg+ to the Lich log, and to stdout
      # when that is a terminal (as the flags reported their result).
      # Does nothing for any other argument.
      #
      # @param arg [String] one command-line argument
      # @param out [IO] where a terminal user sees the notice
      # @return [Boolean] whether a notice was written
      def self.warn_if_removed(arg, out: $stdout)
        return false unless removed?(arg)

        write_notice(removal_message(arg), out)
      end

      # Writes the deprecation warning for +arg+ to the Lich log, and to
      # stdout when that is a terminal. Does nothing for any other argument.
      #
      # @param arg [String] one command-line argument
      # @param out [IO] where a terminal user sees the warning
      # @return [Boolean] whether a warning was written
      def self.warn_if_deprecated(arg, out: $stdout)
        return false unless deprecated?(arg)

        write_notice(deprecation_message(arg), out)
      end

      # @param message [String]
      # @param out [IO]
      # @return [true]
      # @api private
      def self.write_notice(message, out)
        Lich.log(message)
        out.puts(message) if out.isatty
        true
      end
      private_class_method :write_notice

      # Runs one of the unlink flags: undoes the links it names, then
      # reports the result to the Lich log and stdout.
      #
      # On Windows, writing HKEY_LOCAL_MACHINE needs elevation. When Lich is
      # refused the write, it first reads the saved value, which needs no
      # elevation: if it is gone, nothing was linked and nothing is asked.
      # Otherwise it starts an elevated copy of itself with the same flag
      # and ELEVATED_MARKER through the shell's runas verb (Windows asks the
      # player to allow it), waits up to ELEVATED_WAIT_SECONDS for the saved
      # values to go, and reports what it finds. A value it cannot read
      # counts as still linked. The elevated copy, refused the write even
      # so, fails rather than start another. Under Wine the values are in
      # the prefix's registry.
      #
      # @param flag [String] one of the UNLINK_FLAGS keys
      # @param out [IO] where the result is printed
      # @param argv [Array<String>] the command line, for ELEVATED_MARKER
      # @return [Boolean] whether every link the flag names is now undone or
      #   was never in place
      def self.run_unlink_flag(flag, out: $stdout, argv: ARGV)
        results = unlink(UNLINK_FLAGS.fetch(flag), flag, elevated_copy: argv.include?(ELEVATED_MARKER))
        message = unlink_report(flag, results)
        Lich.log(message)
        out.puts(message)
        !results.value?(:failed)
      end

      # @param names [Array<Symbol>] keys of LINKS
      # @param flag [String] the unlink flag, for an elevated copy to rerun
      # @param elevated_copy [Boolean] whether this is the copy a refused
      #   Lich started, which must not start another
      # @return [Hash{Symbol=>Symbol}] each name => +:unlinked+,
      #   +:not_linked+ or +:failed+
      # @api private
      def self.unlink(names, flag, elevated_copy: false)
        results = names.to_h { |name| [name, unlink_one(LINKS.fetch(name))] }
        denied = results.select { |_name, result| result == :denied }.keys
        return results if denied.empty?

        if elevated_copy
          denied.each do |name|
            Lich.log("error: the elevated Lich was refused write access to HKEY_LOCAL_MACHINE\\#{LINKS.fetch(name)[:key]}")
            results[name] = :failed
          end
          return results
        end

        elevated = start_elevated(flag)
        deadline = now + ELEVATED_WAIT_SECONDS
        denied.each do |name|
          results[name] = elevated && wait_until_unlinked(LINKS.fetch(name), deadline) ? :unlinked : :failed
        end
        results
      end
      private_class_method :unlink

      # @param link [Hash] one of LINKS
      # @return [Symbol] +:unlinked+, +:not_linked+, +:denied+ (Windows, not
      #   elevated) or +:failed+
      # @api private
      def self.unlink_one(link)
        if Lich.windows?
          require_relative '../common/windows_registry'
          case Lich::Common::WindowsRegistry.move_string(link[:key], from: link[:saved], to: link[:target], view: 32)
          when :moved then :unlinked
          when :absent then :not_linked
          when :denied then saved_state(link) == :absent ? :not_linked : :denied
          else :failed
          end
        elsif defined?(::Wine)
          saved = ::Wine.registry_gets("HKEY_LOCAL_MACHINE\\#{link[:key]}\\#{link[:saved]}")
          return :not_linked unless saved.is_a?(String) && !saved.empty?

          restored = ::Wine.registry_puts("HKEY_LOCAL_MACHINE\\#{link[:key]}\\#{link[:target]}", saved) &&
                     ::Wine.registry_puts("HKEY_LOCAL_MACHINE\\#{link[:key]}\\#{link[:saved]}", '')
          restored ? :unlinked : :failed
        else
          :not_linked
        end
      end
      private_class_method :unlink_one

      # Starts an elevated copy of Lich that reruns +flag+.
      #
      # @param flag [String] the unlink flag
      # @return [Boolean] whether the shell started it (false when the
      #   player declined the elevation prompt)
      # @api private
      def self.start_elevated(flag)
        require_relative '../common/windows_native'
        require_relative '../common/ruby_executable'
        script = $PROGRAM_NAME.split(%r{[/\\]}).last
        result = Lich::Common::WindowsNative.shell_execute(
          operation: 'runas', file: Lich::Common::RubyExecutable.resolve,
          parameters: "\"#{script}\" #{flag} #{ELEVATED_MARKER}", directory: LICH_DIR.tr('/', '\\')
        )
        Lich.log("error: could not start an elevated Lich to run #{flag} (ShellExecute #{result.code}, error #{result.last_error.inspect})") unless result.success?
        result.success?
      end
      private_class_method :start_elevated

      # @param link [Hash] one of LINKS
      # @param deadline [Float] a reading of now to give up at
      # @return [Boolean] whether its saved value was seen gone by +deadline+;
      #   a value that cannot be read is never taken as gone
      # @api private
      def self.wait_until_unlinked(link, deadline)
        loop do
          state = saved_state(link)
          return true if state == :absent

          if now >= deadline
            Lich.log("error: could not read HKEY_LOCAL_MACHINE\\#{link[:key]}\\#{link[:saved]} to confirm the unlink") if state == :unreadable
            return false
          end

          pause(0.5)
        end
      end
      private_class_method :wait_until_unlinked

      # Windows only.
      #
      # @param link [Hash] one of LINKS
      # @return [Symbol] +:present+, +:absent+ or +:unreadable+ for its saved
      #   value (see WindowsRegistry.string_state)
      # @api private
      def self.saved_state(link)
        require_relative '../common/windows_registry'
        Lich::Common::WindowsRegistry.string_state(link[:key], link[:saved], view: 32)
      end
      private_class_method :saved_state

      # @param flag [String] the unlink flag
      # @param results [Hash{Symbol=>Symbol}] from unlink
      # @return [String] one line on what happened
      # @api private
      def self.unlink_report(flag, results)
        if flag == '--uninstall'
          return 'Uninstall failed.' if results.value?(:failed)
          return 'Uninstall was successful.' if results.value?(:unlinked)

          "Nothing to uninstall: neither SGE nor SAL files were linked to Lich#{wine_prefix_note}."
        else
          name, result = results.first
          label = LINKS.fetch(name)[:label]
          case result
          when :unlinked then "Successfully unlinked from #{label}."
          when :not_linked then "Lich was not linked to #{label}#{wine_prefix_note}; nothing to undo."
          else "Failed to unlink from #{label}."
          end
        end
      end
      private_class_method :unlink_report

      # @return [String] ' in the Wine prefix PATH' under Wine, else ''
      # @api private
      def self.wine_prefix_note
        return '' if Lich.windows? || !defined?(::Wine::PREFIX)

        " in the Wine prefix #{::Wine::PREFIX}"
      end
      private_class_method :wine_prefix_note

      # @return [Float] a monotonic clock reading, in seconds
      # @api private
      def self.now
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
      private_class_method :now

      # @param seconds [Numeric]
      # @return [void]
      # @api private
      def self.pause(seconds)
        sleep(seconds)
      end
      private_class_method :pause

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
