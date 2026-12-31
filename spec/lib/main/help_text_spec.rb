# frozen_string_literal: true

require 'rspec'

# login_spec_helper sets up Lich::Util, which game_selection pulls in transitively
# by way of Authentication::LoginHelpers.
require_relative '../../login_spec_helper'
require_relative '../../../lib/main/help_text'
require_relative '../../../lib/common/gui/game_selection'

RSpec.describe Lich::Main::HelpText do
  describe '.render' do
    it 'shows the concise overview by default' do
      output = described_class.render

      expect(output).to include('Lich 5')
      expect(output).to include('lich --help login')
      expect(output).not_to include('--install')
    end

    it 'renders login help with headless guidance' do
      output = described_class.render('login')

      expect(output).to include('--headless PORT')
      expect(output).to include('--headless auto')
      expect(output).to include('--save')
      expect(output).to include('Native saved Saga entries use Saga-managed Via Lich login')
      expect(output).to include('require the matching account credentials to be saved in Saga.')
    end

    it 'says --platinum selects DragonRealms Platinum, since GemStone Platinum is shut down' do
      expect(described_class.render('login')).to match(/^\s*--platinum\s+DragonRealms Platinum \(with --dragonrealms\)$/)
    end

    it 'documents the refresh-characters and add-character account commands' do
      output = described_class.render('accounts')

      expect(output).to include('--refresh-characters ACCOUNT [--frontend FRONTEND] [--game-code CODE[,CODE...]] [--prune]')
      expect(output).to include('--prune also removes saved characters the servers no longer list')
      expect(output).to include('--add-character ACCOUNT CHAR_NAME')
    end

    it 'documents --add-account without a password argument' do
      [described_class.render(nil), described_class.render('accounts')].each do |output|
        expect(output).not_to match(/--add-account \S+ \S*PASSWORD/)
      end
      expect(described_class.render('accounts')).to include('--add-account ACCOUNT [--password-stdin] [--frontend FRONTEND]')
      expect(described_class.render('accounts')).to include(%(printf '%s\\n' "$PASSWORD" | lich --add-account MYACCOUNT --password-stdin))
    end

    it 'says how the --add-account password is supplied, and on which shells each example works' do
      output = described_class.render('accounts')

      expect(output).to include('Prompted for on the terminal; what you type is not shown.')
      expect(output).to include('--password-stdin reads the first line of standard input instead.')
      expect(output).to include('Leading and trailing spaces are part of the password.')
      expect(output).to include('Windows PowerShell 5.1 changes non-ASCII characters')
      expect(output).to match(/# sh, bash, zsh:\n\s+printf /)
      expect(output).to match(/# PowerShell 7:\n\s+\$env:PASSWORD \| lich --add-account MYACCOUNT --password-stdin/)
    end

    it 'documents the password commands without a password argument' do
      output = described_class.render('accounts')

      expect(output).not_to match(/--(?:change-account-password|change-master-password|recover-master-password) [^\n]*PASSWORD/)
      expect(output).not_to include('--master-password')
      expect(output).to include('--change-account-password ACCOUNT [--password-stdin]')
      expect(output).to include('--change-master-password [--password-stdin]')
      expect(output).to include('--recover-master-password [--password-stdin]')
      expect(output).to include('--convert-entries MODE [--password-stdin]')
      expect(output).to include('--change-encryption-mode MODE [--password-stdin]')
    end

    it 'says how passwords are supplied and how spaces are treated' do
      output = described_class.render('accounts')

      expect(output).to include('what you type is not shown')
      expect(output).to include('--change-master-password reads two lines')
      expect(output).to include('Changing to plaintext')
      expect(output).to include('it must be "yes".')
      expect(output).to include('master password cannot begin or end with a space.')
      expect(output).to include(%(printf '%s\\n%s\\n' "$OLD" "$NEW" | lich --change-master-password --password-stdin))
    end

    it 'gives the Windows piping advice for every password command, not only --add-account' do
      output = described_class.render('accounts')
      shared = output[/Passwords for the commands above:.*?(?=\n\s*Password for --add-account:)/m]

      expect(shared).to include('On Windows, pipe a password from PowerShell 7 (pwsh) or cmd.')
      expect(shared).to include('Windows PowerShell 5.1 changes non-ASCII characters in a pipe')
      expect(shared).to include('the changed text becomes the password')
    end

    it 'labels the master-password pipe examples with the shells they work in' do
      output = described_class.render('accounts')

      expect(output).to match(/# sh, bash, zsh:\n\s+printf '%s\\n' "\$MASTER" \| lich --change-encryption-mode enhanced --password-stdin\n\s+printf '%s\\n%s\\n' "\$OLD" "\$NEW" \| lich --change-master-password --password-stdin/)
    end

    it 'lists every game code --game-code accepts' do
      output = described_class.render('accounts')

      Lich::Common::Authentication::LoginHelpers::VALID_GAME_CODES.each do |code|
        name = Lich::Common::GUI::GameSelection::GAME_MAPPING.fetch(code)
        expect(output).to match(/\b#{code}\s+#{Regexp.escape(name)}/)
      end
    end

    it 'does not document game codes the login validator rejects' do
      output = described_class.render('accounts')

      %w[GS4 GSX].each do |retired_code|
        expect(Lich::Common::Authentication::LoginHelpers.valid_game_code?(retired_code)).to be(false)
        expect(output).not_to include(retired_code)
      end
    end

    it 'maps diagnostics requests to automation help' do
      output = described_class.render('diagnostics')

      expect(output).to include('Lich Help: automation')
      expect(output).to include('--active-sessions')
      expect(output).to include('--session-info NAME')
      expect(output).to include('--active-session-dir=PATH')
    end

    it 'requires an explicit flag to suppress the default GTK GUI' do
      output = described_class.render('advanced')

      expect(output).to include('--no-gui, --no-gtk  Run without the GTK GUI (aliases)')
      expect(output).to include('The GTK GUI starts by default. To suppress it, pass --no-gui or --no-gtk,')
      expect(output).to include('including when using --headless.')
    end

    it 'documents multi-client detachable behavior' do
      output = described_class.render('advanced')

      expect(output).to include('Multiple frontends may attach to one detachable port.')
      expect(output).to include('commands from all attached frontends are processed serially')
    end

    it 'documents the proxy handshake replacement and both of its kill switches' do
      output = described_class.render('advanced')

      expect(output).to match(/^  --keep-fe-string$/)
      expect(output).to include("has it\n  replaced with Lich's, so every session gets the same game stream")
      expect(output).to include('--keep-fe-string forwards the frontend\'s own handshake instead')
      expect(output).to include(';e Lich.keep_fe_string = true')
    end

    it 'lists every supported path option' do
      output = described_class.render('paths')

      expect(output).to include('--home=PATH')
      expect(output).to include('--script-dir=PATH')
      expect(output).to include('--data-dir=PATH')
      expect(output).to include('--temp-dir=PATH')
      expect(output).to include('--map-dir=PATH')
      expect(output).to include('--log-dir=PATH')
      expect(output).to include('--backup-dir=PATH')
      expect(output).to include('--lib-dir=PATH')
      expect(output).to include('--hosts-dir=PATH')
      expect(output).to include('--hosts-file=PATH')
      expect(output).to include('--active-session-dir=PATH')
    end
  end

  describe '.topic_from_argv' do
    it 'extracts the topic after --help' do
      expect(described_class.topic_from_argv(%w[--help login], '--help')).to eq('login')
    end

    it 'extracts the topic from inline --help syntax' do
      expect(described_class.topic_from_argv(['--help=accounts'], '--help=accounts')).to eq('accounts')
    end
  end
end
