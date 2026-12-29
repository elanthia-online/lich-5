# frozen_string_literal: true

require 'rspec'
require 'stringio'

# login_spec_helper stubs Gtk and Lich::Util for the GUI auth module. The code
# under test is the real LoginHelpers, Authenticator, CLI and GUI modules.
require_relative '../../../login_spec_helper'
require_relative '../../../../lib/common/authentication/login_helpers'
require_relative '../../../../lib/common/authentication/authenticator'
require_relative '../../../../lib/common/authentication/cli'
require_relative '../../../../lib/common/authentication/gui'

# A saved entry can still carry GSX (GemStone Platinum) after the instance shut
# down. Every login path that reads saved entries must refuse it with the
# reason, before the password is unlocked or sent anywhere.
RSpec.describe 'saved entries on a retired instance' do
  let(:auth) { Lich::Common::Authentication }
  let(:refusal) do
    'GemStone IV Platinum (GSX) has been shut down, so Lich can no longer log in to it. ' \
      'Remove Platchar from your saved entries.'
  end

  describe 'Authentication.authenticate' do
    it 'raises RetiredGameCodeError before contacting EAccess or the web login' do
      expect(auth).not_to receive(:authenticate_via_eaccess)
      expect(auth::WebLogin).not_to receive(:auth_with_timeout)

      expect {
        auth.authenticate(account: 'ACCT', password: 'secret', character: 'Platchar', game_code: 'GSX')
      }.to raise_error(auth::RetiredGameCodeError, refusal)
    end

    it 'raises a FatalAuthError, so it is never retried and the GUI shows its message' do
      expect(auth::RetiredGameCodeError.ancestors).to include(auth::FatalAuthError)
    end

    it 'leaves live and legacy requests alone' do
      allow(auth).to receive(:authenticate_via_eaccess).and_return(:authenticated)

      expect(auth.authenticate(account: 'ACCT', password: 'secret', character: 'Primechar', game_code: 'GS3'))
        .to eq(:authenticated)
      expect(auth.authenticate(account: 'ACCT', password: 'secret', legacy: true)).to eq(:authenticated)
    end
  end

  describe 'CLI.execute' do
    let(:cli) { auth::CLI }
    let(:characters) { [{ char_name: 'Platchar', game_code: 'GSX', frontend: 'stormfront' }] }
    let(:entry_data) do
      { encryption_mode: 'plaintext', accounts: { 'ACCT' => { password: 'secret', characters: characters } } }
    end

    before do
      allow(cli).to receive(:load_entry_data).and_return(entry_data)
      allow(Lich).to receive(:log)
    end

    def execute_quietly(name)
      original = $stderr
      $stderr = StringIO.new
      [cli.execute(name, game_code: :__unset, frontend: :__unset, custom_launch: :__unset, data_dir: '/saved'), $stderr.string]
    ensure
      $stderr = original
    end

    it 'raises the reason for main.rb to print, without unlocking the password or authenticating' do
      expect(cli).not_to receive(:decrypt_and_authenticate)

      expect { execute_quietly('Platchar') }.to raise_error(auth::RetiredGameCodeError, refusal)
    end

    context 'when the saved code is lowercase (a hand-edited entry.yaml)' do
      let(:characters) { [{ char_name: 'Platchar', game_code: 'gsx', frontend: 'stormfront' }] }

      it 'still refuses it' do
        expect(cli).not_to receive(:decrypt_and_authenticate)

        expect { execute_quietly('Platchar') }.to raise_error(auth::RetiredGameCodeError, refusal)
      end
    end

    context 'when the same name also has a live entry' do
      let(:characters) do
        [{ char_name: 'Platchar', game_code: 'GSX', frontend: 'stormfront' },
         { char_name: 'Platchar', game_code: 'GS3', frontend: 'stormfront' }]
      end

      it 'logs in with the live entry' do
        expect(cli).to receive(:decrypt_and_authenticate)
          .with(hash_including(char_name: 'Platchar', game_code: 'GS3'), entry_data, auth_provider: :eaccess)
          .and_return(['GAME=GS3'])

        result, stderr = execute_quietly('Platchar')

        expect(result).to eq(['GAME=GS3'])
        expect(stderr).to be_empty
      end
    end
  end

  describe 'GUI.authenticate_and_launch' do
    it 'hands the reason to the error callback and re-enables the Play button' do
      button = double('Gtk::Button')
      allow(button).to receive(:sensitive=)
      errors = []
      launched = false

      auth::GUI.authenticate_and_launch(
        button: button,
        login_info: { user_id: 'ACCT', password: 'secret', char_name: 'Platchar', game_code: 'GSX', frontend: 'stormfront' },
        on_success: ->(_launch_data) { launched = true },
        on_error: ->(message) { errors << message }
      )

      expect(errors).to eq([refusal])
      expect(launched).to be(false)
      expect(button).to have_received(:sensitive=).with(false).ordered
      expect(button).to have_received(:sensitive=).with(true).ordered
    end
  end
end
