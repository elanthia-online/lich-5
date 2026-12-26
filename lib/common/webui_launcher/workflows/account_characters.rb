# frozen_string_literal: true

require_relative '../../authentication/account_characters'

module Lich
  module Common
    class WebUILauncher
      # Shown in the Create Character dialog. Saga-managed auto-login has no
      # generator form, so a generator launch always uses Lich's handoff, which a
      # running Saga ignores.
      GENERATOR_SAGA_NOTE = 'If you choose Saga, close Saga first: a running Saga ignores the new session.'

      # Opens the Create Character dialog for the selected account, preselecting
      # the account's most-played game and most-used frontend.
      # @param _event [WebUI::Runtime::EventContext] unused originating event; selection is server-owned
      # @return [void]
      def begin_create_character(_event)
        opened = @mutex.synchronize do
          account = selected_account_locked
          next false unless account

          @modal = { kind: :create_character, account: account, error: nil, **account_defaults_locked(account) }
          true
        end
        refresh if opened
      end

      # Validates the dialog's game and frontend, then authenticates into the
      # character generator off the page thread and launches the session.
      # @param event [WebUI::Runtime::EventContext] dialog response with the game and frontend selects
      # @return [void]
      def create_character_response(event)
        return cancel_character_dialog(:generator) unless event.payload[:button] == 'create'

        modal = @mutex.synchronize { @modal&.dup if @modal&.fetch(:kind, nil) == :create_character }
        return unless modal

        values = submission_values(event.submission)
        game_code = submitted(values, 'select:generator-game').to_s
        frontend = submitted(values, 'select:generator-frontend').to_s
        error = character_choice_error(game_code, frontend)
        # A refused value is not offered, so the dialog keeps its previous choices.
        return reopen_modal(modal.merge(error: error)) if error

        choice = modal.merge(game_code: game_code, frontend: frontend)

        operation = begin_operation(:generator, event)
        refresh
        post_operation(operation) { perform_generator_launch(operation, choice) }
      end

      # Opens the Refresh Characters dialog for the selected account.
      # @param _event [WebUI::Runtime::EventContext] unused originating event; selection is server-owned
      # @return [void]
      def begin_refresh_characters(_event)
        opened = @mutex.synchronize do
          account = selected_account_locked
          next false unless account

          @modal = { kind: :refresh_characters, account: account, error: nil,
                     frontend: account_defaults_locked(account)[:frontend], prune: false }
          true
        end
        refresh if opened
      end

      # Fetches the account's characters from the game servers, stores the ones
      # not yet saved and, when Prune is checked, removes saved characters the
      # server no longer lists.
      # @param event [WebUI::Runtime::EventContext] dialog response with the frontend select and prune checkbox
      # @return [void]
      def refresh_characters_response(event)
        return cancel_character_dialog(:refresh_characters) unless event.payload[:button] == 'refresh'

        modal = @mutex.synchronize { @modal&.dup if @modal&.fetch(:kind, nil) == :refresh_characters }
        return unless modal

        values = submission_values(event.submission)
        frontend = submitted(values, 'select:refresh-frontend').to_s
        prune = submitted(values, 'checkbox:refresh-prune') == true
        error = character_choice_error(nil, frontend)
        return reopen_modal(modal.merge(prune: prune, error: error)) if error

        choice = modal.merge(frontend: frontend, prune: prune)

        operation = begin_operation(:refresh_characters, event)
        refresh
        post_operation(operation) { perform_character_refresh(operation, choice) }
      end

      private

      # Authenticates into the character generator and starts the session: a
      # persistent child (spawned as --login NEW --account=) when the launcher
      # stays open, otherwise a handoff that closes the launcher.
      # @param operation [Operation] cancelable generator token
      # @param choice [Hash] :account, :game_code and :frontend from the dialog
      # @return [void]
      # @api private
      def perform_generator_launch(operation, choice)
        account = choice.fetch(:account)
        game_code = choice.fetch(:game_code)
        frontend = choice.fetch(:frontend)
        unless frontend_available?(frontend, refresh: true)
          label = @frontend_options.find { |option| option[:value] == frontend }&.fetch(:label) || frontend
          message = "#{label} is not available on this computer. Check its configuration in Frontends, or choose another front end."
          return fail_operation(operation, RuntimeError.new('generator frontend is unavailable'), modal: choice.merge(error: message))
        end

        failure = 'The saved account password could not be read. Check the encryption settings and retry.'
        credential = @catalog.account_credential(account)
        launch = nil
        credential.consume do |password|
          failure = 'Could not start the character generator. Check the account credentials and service availability, then retry.'
          auth = @authenticator.authenticate(account: account, password: password, game_code: game_code, generator: true)
          failure = 'Login succeeded, but launch preparation failed. Check the front end configuration and debug log.'
          launch = @launch_data.prepare(auth, frontend, nil, nil)
        end
        failure = 'Login succeeded, but the session could not be launched. Check the front end configuration and debug log.'
        if @persistent
          child_launch(operation, launch, { user_id: account, char_name: 'NEW', game_code: game_code, frontend: frontend,
                                            custom_launch: nil, custom_launch_dir: nil, generator: true })
        else
          terminal_launch(operation, launch, :generator)
        end
      rescue StandardError => error
        fail_operation(operation, error, modal: choice.merge(error: generator_failure_message(error, game_code, failure)))
      ensure
        credential&.discard!
      end

      # Refreshes one account's saved characters from the game servers in one
      # catalog write, then reports what changed.
      # @param operation [Operation] cancelable refresh token
      # @param choice [Hash] :account, :frontend and :prune from the dialog
      # @return [void]
      # @api private
      def perform_character_refresh(operation, choice)
        account = choice.fetch(:account)
        credential = @catalog.account_credential(account)
        auth = nil
        credential.consume { |password| auth = @authenticator.authenticate(account: account, password: password, legacy: true) }
        selection = Authentication::AccountCharacters.select(auth, prune: choice.fetch(:prune))
        result = nil
        # The reload shares the write's gate: a Cancel that arrives after the
        # write was admitted then still finds the catalog showing what was saved.
        return unless commit(operation) do
          result = @catalog.refresh_account_characters(account) do |stored|
            Authentication::AccountCharacters.changes(selection, stored, choice.fetch(:frontend))
          end
          @mutex.synchronize { reload_catalog_locked }
        end

        complete(operation) { @modal = nil }
        set_notice(refresh_summary(account, result, selection, choice.fetch(:prune)), :info)
      rescue StandardError => error
        message = case error
                  when Authentication::AccountCharacters::Error then error.message
                  when Catalog::MasterPasswordRequired then MASTER_PASSWORD_LOCKED_HINT
                  when Catalog::LegacyConversionRequired then LEGACY_CONVERSION_GUIDANCE
                  else 'Character refresh failed. Check the account credentials and service availability, then retry.'
                  end
        fail_operation(operation, error, modal: choice.merge(error: message))
      ensure
        credential&.discard!
      end

      # Describes a completed refresh in one line.
      # @param account [String] refreshed account
      # @param result [Hash] Catalog#refresh_account_characters result
      # @param selection [Authentication::AccountCharacters::Selection] filtered server list
      # @param prune [Boolean] whether removal was requested
      # @return [String] user-facing summary
      # @api private
      def refresh_summary(account, result, selection, prune)
        changes = result.fetch(:changes)
        parts = [changes.new_characters.empty? ? 'no new characters' : "#{changes.new_characters.length} added"]
        parts << "#{result.fetch(:removed).length} removed" if prune
        parts << "#{changes.found} found"
        summary = "Characters refreshed for account #{account} (#{parts.join(', ')})."
        return summary if selection.skipped_codes.empty?

        "#{summary} Nothing was removed on #{selection.skipped_codes.join(', ')}: the server's list came back " \
          'incomplete. Refresh again to retry.'
      end

      # Chooses the message a failed generator launch shows in its dialog.
      # @param error [StandardError] failure raised by the launch
      # @param game_code [String] game the generator was asked for
      # @param fallback [String] message for the step that failed
      # @return [String] authored, secret-free message
      # @api private
      def generator_failure_message(error, game_code, fallback)
        return MASTER_PASSWORD_LOCKED_HINT if error.is_a?(Catalog::MasterPasswordRequired)
        return LEGACY_CONVERSION_GUIDANCE if error.is_a?(Catalog::LegacyConversionRequired)
        return fallback unless error.message.include?('GENERATOR_NOT_AVAILABLE')

        "This account can't create a character on #{GAME_REALMS.fetch(game_code, game_code)}. " \
          'It needs a subscription or trial for that game.'
      end

      # Refuses a game or frontend the dialog did not offer.
      # @param game_code [String, nil] submitted game, or nil when the dialog has none
      # @param frontend [String] submitted frontend
      # @return [String, nil] authored refusal, or nil when both are offered
      # @api private
      def character_choice_error(game_code, frontend)
        return 'Choose a supported game.' if game_code && GAMES.none? { |option| option[:value] == game_code }
        return 'Choose a supported front end.' if @frontend_options.none? { |option| option[:value] == frontend }

        nil
      end

      # Closes a character dialog and abandons its running operation, so work
      # still waiting on the game server can no longer write or launch. A write
      # or launch already admitted through {#commit} finishes first, because
      # this waits on the same gate.
      # @param kind [Symbol] operation the dialog starts (:generator or :refresh_characters)
      # @return [void]
      # @api private
      def cancel_character_dialog(kind)
        @commit_mutex.synchronize do
          @mutex.synchronize do
            @active.delete(kind)
            @modal = nil
          end
        end
        refresh
      end

      # Redisplays a dialog with the user's choices and a refusal.
      # @param modal [Hash] dialog state to show
      # @return [void]
      # @api private
      def reopen_modal(modal)
        @mutex.synchronize { @modal = modal }
        refresh
      end

      # The game and frontend most of an account's saved characters use, limited
      # to the options the dialogs offer: GS Prime and stormfront (or the first
      # offered frontend) when the account has none.
      # @param account [String] saved account name
      # @return [Hash] :game_code and :frontend
      # @api private
      def account_defaults_locked(account)
        saved = @entries.select { |entry| entry.user_id == account }
        game_code = Authentication::AccountCharacters.most_common(
          saved.map(&:game_code).select { |code| GAMES.any? { |option| option[:value] == code } }
        )
        offered = @frontend_options.map { |option| option[:value] }
        frontend = Authentication::AccountCharacters.most_common(saved.map(&:frontend).select { |name| offered.include?(name) })
        fallback = Authentication::AccountCharacters::DEFAULT_FRONTEND
        frontend ||= offered.include?(fallback) ? fallback : offered.first
        { game_code: game_code || 'GS3', frontend: frontend }
      end
    end
  end
end
