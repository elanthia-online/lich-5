# frozen_string_literal: true

module Lich
  module Common
    class WebUILauncher
      private

      # Builds the active launcher dialog and binds its response handler.
      # Unlock input belongs to the dialog and is submitted on its response.
      # @param ui [WebUI::TreeBuilder] builder receiving the dialog widgets
      # @param modal [Hash] dialog kind and optional error or confirmation body
      # @param state [Hash] captured presentation state (frontend options for the character dialogs)
      # @return [void]
      # @api private
      def render_modal(ui, modal, state = {})
        launcher = self
        case modal[:kind]
        when :unlock
          secret = nil
          dialog = ui.dialog(key: 'unlock-dialog', title: 'Enter Master Password', body: modal[:error].to_s,
                             no_viewer: :abort, cancel_button: 'cancel', default_button: 'unlock', buttons: [
                               { id: 'cancel', label: 'Cancel' }, { id: 'unlock', label: 'Unlock', variant: 'primary' },
                             ], on: { response: ->(event) { launcher.unlock_response(event, secret.cid) } }) do
            secret = password_input(key: 'unlock-master', label: 'Master Password')
          end
          ui.submit(dialog, [secret])
        when :change_password
          fields = []
          body = ["Account: #{modal[:account]}", modal[:error]].compact.join("\n")
          dialog = ui.dialog(key: 'change-password-dialog', title: 'Change Password', body: body,
                             no_viewer: :abort, cancel_button: 'cancel', default_button: 'change', buttons: [
                               { id: 'cancel', label: 'Cancel' }, { id: 'change', label: 'Change Password', variant: 'primary' },
                             ], on: { response: ->(event) { launcher.change_password_response(event, fields.map(&:cid)) } }) do
            fields << password_input(key: 'change-password-current', label: 'Current Password')
            fields << password_input(key: 'change-password-new', label: 'New Password')
            fields << password_input(key: 'change-password-confirm', label: 'Confirm Password')
          end
          ui.submit(dialog, fields)
        when :create_character
          fields = []
          body = ["Account: #{modal[:account]}", 'Choose a game and front end, then create the character in the ' \
                                                 'game. Use Refresh Characters afterwards to save it.',
                  GENERATOR_SAGA_NOTE, modal[:error]].compact.join("\n")
          dialog = ui.dialog(key: 'create-character-dialog', title: 'Create Character', body: body,
                             no_viewer: :abort, cancel_button: 'cancel', default_button: 'create', buttons: [
                               { id: 'cancel', label: 'Cancel' }, { id: 'create', label: 'Create Character', variant: 'primary' },
                             ], on: { response: ->(event) { launcher.create_character_response(event) } }) do
            fields << select(key: 'generator-game', label: 'Game', options: GAMES.map(&:dup), value: modal[:game_code])
            fields << launcher.__send__(:modal_frontend_select, self, 'generator-frontend', modal, state)
          end
          ui.submit(dialog, fields)
        when :refresh_characters
          fields = []
          body = ["Account: #{modal[:account]}", 'Fetches this account\'s characters from the game servers and ' \
                                                 'saves any that are not saved yet.', modal[:error]].compact.join("\n")
          dialog = ui.dialog(key: 'refresh-characters-dialog', title: 'Refresh Characters', body: body,
                             no_viewer: :abort, cancel_button: 'cancel', default_button: 'refresh', buttons: [
                               { id: 'cancel', label: 'Cancel' }, { id: 'refresh', label: 'Refresh', variant: 'primary' },
                             ], on: { response: ->(event) { launcher.refresh_characters_response(event) } }) do
            fields << launcher.__send__(:modal_frontend_select, self, 'refresh-frontend', modal, state,
                                        label: 'Frontend for new characters')
            fields << checkbox(key: 'refresh-prune', label: 'Also remove saved characters the server no longer lists',
                               checked: modal[:prune] == true)
          end
          ui.submit(dialog, fields)
        when :confirm_delete
          ui.dialog(key: 'delete-dialog', title: 'Confirm Removal', body: modal[:body], no_viewer: :abort,
                    cancel_button: 'cancel',
                    buttons: [{ id: 'cancel', label: 'Cancel' }, { id: 'remove', label: 'Remove', variant: 'danger' }],
                    on: { response: ->(event) { launcher.delete_response(event) } })
        end
      end

      # Builds a frontend select for a character dialog from the offered frontends.
      # @param ui [WebUI::TreeBuilder] builder receiving the select
      # @param key [String] component key
      # @param modal [Hash] dialog state holding the chosen :frontend
      # @param state [Hash] captured presentation state with :frontend_options
      # @param label [String] field label
      # @return [WebUI::TreeBuilder::Draft] the select, for the dialog's submission
      # @api private
      def modal_frontend_select(ui, key, modal, state, label: 'Frontend')
        options = Array(state[:frontend_options]).map(&:dup)
        props = { key: key, label: label, options: options, disabled: options.empty? }
        props[:value] = modal[:frontend] || options.first[:value] unless options.empty?
        ui.select(**props)
      end
    end
  end
end
