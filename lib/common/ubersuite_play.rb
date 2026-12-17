# frozen_string_literal: true

module Lich
  module Common
    # Opt-in launcher choice that plays a saved entry in the UberSuite WebUI
    # frontend script instead of the entry's own frontend.
    #
    # The session runs headless (+--without-frontend+) under Saga's stream
    # identity (+--saga+), a pairing Lich already supports for headless logins
    # ({Authentication::LoginHelpers.resolve_headless_frontend}), and starts the
    # script once the character is in the game (+--start-scripts+). The saved
    # entry, its credentials and its frontend are not changed: the choice only
    # replaces how one Play starts the session.
    module UberSuitePlay
      # Script that becomes the game window.
      SCRIPT = 'ubersuite_webui_frontend'
      # Launcher label for the choice.
      LABEL = 'Play in UberSuite (Lich Webui Frontend)'
      # Explains the choice beside its control.
      TOOLTIP = "On: GemStone entries open ;#{SCRIPT} as the game window. " \
                "Other entries and Play with the option off use the saved front end."
      # Frontend identity the headless session reports to scripts.
      FRONTEND = 'saga'
      HEADLESS_FLAG = '--without-frontend'
      IDENTITY_FLAG = "--#{FRONTEND}"
      START_PREFIX = '--start-scripts='
      MANAGED_FLAG = '--ubersuite-launch'
      SHUTDOWN_SOURCE = :ubersuite_launcher
      FAILURE_NOTICE = 'UberSuite became unavailable, so Lich ended this game session. ' \
                       'See the Lich debug log, or turn off Play in UberSuite and log in again.'

      class << self
        # @param game_code [String] saved-entry game instance code
        # @return [Boolean] whether the UberSuite script supports the entry
        def supported_game?(game_code)
          game_code.to_s.upcase.start_with?('GS')
        end

        # Whether the launcher made UberSuite responsible for the only game window.
        # @param argv [Array<String>] this session's arguments
        # @return [Boolean] whether core should supervise the frontend script
        def managed_session?(argv)
          argv.include?(MANAGED_FLAG) && argv.include?(HEADLESS_FLAG) &&
            argv.none? { |arg| arg == '--pipe' || arg.match?(/\A--detachable-client(?:=|\z)/i) }
        end

        # Start and watch the sole frontend off the game parser thread so
        # shutdown can still receive the server's reply.
        # @return [Thread] frontend supervisor
        def supervise
          Thread.new do
            begin
              script = Script.start(SCRIPT) if Script.startable_as?(SCRIPT)
              script ||= (Script.running + Script.hidden).find { |running| running.name.casecmp?(SCRIPT) }
              script&.join
            rescue ScriptError, StandardError => error
              Lich.log("error: UberSuite frontend failed (#{error.class})")
            ensure
              unless ShutdownCoordinator.requested?
                Lich.log("error: #{FAILURE_NOTICE}")
                Lich::Main::UserExitDispatch.run_orderly_user_shutdown(
                  source: SHUTDOWN_SOURCE, server_exit_command: "#{$cmd_prefix}quit"
                )
              end
            end
          end
        end

        # Reports why a Play in UberSuite cannot start, before any credential is
        # read or any account is authenticated.
        # @param script_exists [#call] receives the script name, true when installed
        # @param presentation_enabled [#call] true when WebUI windows may open
        # @return [String, nil] authored, secret-free reason, or nil when ready
        def preflight(script_exists: method(:script_installed?),
                      presentation_enabled: method(:presentation_enabled?))
          unless presentation_enabled.call == true
            return "#{LABEL} is on, but WebUI windows are disabled in this Lich (--no-gui). " \
                   "Start Lich without --no-gui, or turn the option off to play with the entry's front end."
          end
          unless script_exists.call(SCRIPT) == true
            return "#{LABEL} is on, but the #{SCRIPT} script is not installed. " \
                   "Install it in the scripts folder, or turn the option off to play with the entry's front end."
          end

          nil
        rescue StandardError => error
          Lich.log("warning: #{LABEL} preflight failed error=#{error.class}") if Lich.respond_to?(:log)
          "#{LABEL} could not check its requirements. See the debug log, or turn the option off."
        end

        # Lich command-line arguments with the UberSuite flags added. An existing
        # +--start-scripts+ list keeps its scripts and gains {SCRIPT} once.
        # @param argv [Array<String>] arguments to extend; not modified
        # @return [Array<String>] new argument list
        def with_flags(argv)
          out = argv.dup
          out << HEADLESS_FLAG unless out.include?(HEADLESS_FLAG)
          out << IDENTITY_FLAG unless out.include?(IDENTITY_FLAG)
          out << MANAGED_FLAG unless out.include?(MANAGED_FLAG)
          at = out.index { |arg| arg.start_with?(START_PREFIX) }
          if at
            out[at] = START_PREFIX + start_scripts(out[at].delete_prefix(START_PREFIX)).join(',')
          else
            out << (START_PREFIX + SCRIPT)
          end
          out
        end

        # Startup script list with {SCRIPT} appended once.
        # @param existing [String, Array<String>, nil] comma-separated names or a list
        # @return [Array<String>] script names in start order
        def start_scripts(existing = nil)
          names = Array(existing).flat_map { |value| value.to_s.split(',') }.map(&:strip).reject(&:empty?)
          names | [SCRIPT]
        end

        private

        def script_installed?(name)
          defined?(Lich::Common::Script) ? Lich::Common::Script.startable_as?(name) == true : false
        end

        def presentation_enabled?
          defined?(Lich::WebUI) && Lich::WebUI.respond_to?(:presentation_enabled?) ? Lich::WebUI.presentation_enabled? : false
        end
      end
    end
  end
end
