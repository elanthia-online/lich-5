# frozen_string_literal: true

require 'stringio'

require_relative '../../../spec_helper'
require_relative '../../../login_spec_helper'
require_relative '../../../support/hidden_terminal'
require_relative '../../../../lib/common/cli/cli_orchestration'

RSpec.describe Lich::Common::CLI::CLIOrchestration do
  around do |example|
    original_stdout = $stdout
    $stdout = StringIO.new
    example.run
    $stdout = original_stdout
  end

  before do
    stub_const('LICH_DIR', '/tmp/lich')
  end

  describe '.handle_add_account' do
    let(:cli_password) { Lich::Common::Authentication::CLIPassword }

    # Stands in for a terminal: io/console's IO#getpass reads one line with
    # echo off and returns it without the line ending, or nil at end-of-input.
    let(:terminal) do
      Class.new do
        attr_reader :prompts

        def initialize(line)
          @line = line
          @prompts = []
        end

        # io/console's IO#noecho: runs the block with echo off; getpass
        # fails outside it.
        include HiddenTerminalGuard

        def tty? = true

        def iflush; end

        # A prompt passed here would go to $stderr, which Lich points at
        # the debug log, so callers must print their own and pass none.
        def getpass(prompt = nil)
          require_hidden!
          @prompts << prompt
          @line
        end

        def gets
          raise 'a terminal password must be read with getpass, not gets'
        end
      end
    end

    around do |example|
      original_stdin = $stdin
      example.run
    ensure
      $stdin = original_stdin
    end

    before do
      allow(Lich::Common::Authentication::EntryStore).to receive(:yaml_file_path).and_return('/nonexistent/entry.yaml')
      allow(Lich::Common::CLI::CLIConversion).to receive(:conversion_needed?).and_return(false)
      allow(Lich::Common::CLI::CLIConversion).to receive(:convert).and_return(true)
      allow(cli_password).to receive(:add_account).and_return(0)
    end

    def run_add_account(argv, stdin:)
      stub_const('ARGV', argv)
      $stdin = stdin
      status = nil
      expect { described_class.handle_add_account }.to raise_error(SystemExit) { |e| status = e.status }
      status
    end

    def expect_command_line_refusal
      expect($stdout.string).to include('error: PASSWORD on the command line is no longer accepted')
      expect($stdout.string).to include('--password-stdin')
      expect(cli_password).not_to have_received(:add_account)
    end

    context 'with a password on the command line (no longer accepted)' do
      # A pipe that would fail the example if anything read the password from it.
      let(:untouched_stdin) { StringIO.new("should-not-be-read\n") }

      it 'exits 1 without reading stdin or adding the account, and never echoes the password' do
        expect(run_add_account(['-aa', 'DOUG', 'hunter2-unique'], stdin: untouched_stdin)).to eq(1)
        expect_command_line_refusal
        expect($stdout.string).not_to include('hunter2-unique')
        expect(untouched_stdin.pos).to eq(0)
      end

      it 'refuses it before an explicit --frontend' do
        expect(run_add_account(['--add-account', 'DOUG', 'secret', '--frontend', 'wizard'], stdin: untouched_stdin)).to eq(1)
        expect_command_line_refusal
      end

      it 'refuses it after --frontend given before the command' do
        expect(run_add_account(['--frontend', 'wizard', '--add-account', 'DOUG', 'secret'], stdin: untouched_stdin)).to eq(1)
        expect_command_line_refusal
      end

      it 'refuses an empty PASSWORD, so an unset shell variable never reaches the server' do
        expect(run_add_account(['-aa', 'DOUG', ''], stdin: untouched_stdin)).to eq(1)
        expect_command_line_refusal
      end

      it 'refuses it alongside --password-stdin without reading stdin' do
        expect(run_add_account(['-aa', 'DOUG', 'secret', '--password-stdin'], stdin: untouched_stdin)).to eq(1)
        expect_command_line_refusal
        expect(untouched_stdin.pos).to eq(0)
      end

      it 'reads --frontend right after ACCOUNT as the flag, so a missing value is an error before any prompt' do
        tty = terminal.new('typed')

        expect(run_add_account(['-aa', 'DOUG', '--frontend'], stdin: tty)).to eq(1)
        expect($stdout.string).to include('error: --frontend requires a value')
        expect($stdout.string).not_to include('no longer accepted')
        expect(tty.prompts).to be_empty
        expect(cli_password).not_to have_received(:add_account)
      end
    end

    context 'with a terminal prompt' do
      it 'prompts without echo and passes the typed password through, whitespace intact' do
        tty = terminal.new('  pass word ')

        expect(run_add_account(['-aa', 'DOUG'], stdin: tty)).to eq(0)
        expect(tty.prompts).to eq([nil])
        expect($stdout.string).to start_with("Password: \n")
        expect(cli_password).to have_received(:add_account).with('DOUG', '  pass word ', nil, prompt_frontend: true)
        expect($stdout.string).not_to include('deprecated')
      end

      it 'reads -aa DOUG --frontend wizard as the flag and prompts for the password' do
        tty = terminal.new('typed')

        expect(run_add_account(['-aa', 'DOUG', '--frontend', 'wizard'], stdin: tty)).to eq(0)
        expect(cli_password).to have_received(:add_account).with('DOUG', 'typed', 'wizard', prompt_frontend: true)
        expect($stdout.string).not_to include('deprecated')
      end

      it 'exits 1 without prompting when --frontend is invalid' do
        tty = terminal.new('typed')

        expect(run_add_account(['-aa', 'DOUG', '--frontend', 'bogus'], stdin: tty)).to eq(1)
        expect(tty.prompts).to be_empty
        expect(cli_password).not_to have_received(:add_account)
      end

      it 'exits 1 without converting legacy entries when the prompt hits end-of-input' do
        allow(Lich::Common::CLI::CLIConversion).to receive(:conversion_needed?).and_return(true)

        expect(run_add_account(['-aa', 'DOUG'], stdin: terminal.new(nil))).to eq(1)
        expect(Lich::Common::CLI::CLIConversion).not_to have_received(:convert)
        expect(cli_password).not_to have_received(:add_account)
      end

      it 'exits 1 without adding the account when the typed password is empty' do
        expect(run_add_account(['-aa', 'DOUG'], stdin: terminal.new(''))).to eq(1)
        expect($stdout.string).to include('Password cannot be empty')
        expect(cli_password).not_to have_received(:add_account)
      end
    end

    context 'with --password-stdin' do
      it 'reads one line, keeps surrounding spaces, and skips the frontend prompt' do
        pipe = StringIO.new("  pass word \nsecond line\n")

        expect(run_add_account(['-aa', 'DOUG', '--password-stdin'], stdin: pipe)).to eq(0)
        expect(cli_password).to have_received(:add_account).with('DOUG', '  pass word ', nil, prompt_frontend: false)
        expect(pipe.gets).to eq("second line\n")
        expect($stdout.string).not_to include('deprecated')
      end

      it 'removes a Windows line ending' do
        expect(run_add_account(['-aa', 'DOUG', '--password-stdin'], stdin: StringIO.new("secret\r\n"))).to eq(0)
        expect(cli_password).to have_received(:add_account).with('DOUG', 'secret', nil, prompt_frontend: false)
      end

      it 'reads --frontend given after the flag' do
        expect(run_add_account(['-aa', 'DOUG', '--password-stdin', '--frontend', 'avalon'], stdin: StringIO.new("pw\n"))).to eq(0)
        expect(cli_password).to have_received(:add_account).with('DOUG', 'pw', 'avalon', prompt_frontend: false)
      end

      it 'reads --frontend given before the flag' do
        expect(run_add_account(['-aa', 'DOUG', '--frontend', 'avalon', '--password-stdin'], stdin: StringIO.new("pw\n"))).to eq(0)
        expect(cli_password).to have_received(:add_account).with('DOUG', 'pw', 'avalon', prompt_frontend: false)
      end

      it 'accepts a password with no trailing newline' do
        expect(run_add_account(['-aa', 'DOUG', '--password-stdin'], stdin: StringIO.new('pw'))).to eq(0)
        expect(cli_password).to have_received(:add_account).with('DOUG', 'pw', nil, prompt_frontend: false)
      end

      it 'exits 1 without converting legacy entries at end-of-input' do
        allow(Lich::Common::CLI::CLIConversion).to receive(:conversion_needed?).and_return(true)

        expect(run_add_account(['-aa', 'DOUG', '--password-stdin'], stdin: StringIO.new(''))).to eq(1)
        expect($stdout.string).to include('Unable to read password')
        expect(Lich::Common::CLI::CLIConversion).not_to have_received(:convert)
        expect(cli_password).not_to have_received(:add_account)
      end
    end

    context 'with no terminal and no --password-stdin' do
      it 'exits 1 without reading the pipe and points at --password-stdin' do
        pipe = StringIO.new("unrelated bytes\n")

        expect(run_add_account(['-aa', 'DOUG'], stdin: pipe)).to eq(1)
        expect(pipe.pos).to eq(0)
        expect($stdout.string).to include('--password-stdin')
        expect(cli_password).not_to have_received(:add_account)
      end

      it 'prints a usage line without a PASSWORD argument' do
        run_add_account(['-aa', 'DOUG'], stdin: StringIO.new("unrelated bytes\n"))

        expect($stdout.string).to include('--add-account ACCOUNT [--password-stdin] [--frontend FRONTEND]')
        expect($stdout.string).to include('-aa ACCOUNT [--password-stdin] [--frontend FRONTEND]')
        expect($stdout.string).not_to match(/(?:--add-account|-aa) ACCOUNT PASSWORD/)
      end
    end

    it 'exits 1 without reading the password, converting legacy entries or adding the account when --frontend is invalid' do
      allow(Lich::Common::CLI::CLIConversion).to receive(:conversion_needed?).and_return(true)
      pipe = StringIO.new("piped-secret\n")

      expect(run_add_account(['--add-account', 'DOUG', '--frontend', 'bogus', '--password-stdin'], stdin: pipe)).to eq(1)
      expect($stdout.string).to include('error: Invalid value for --frontend: bogus')
      expect(pipe.pos).to eq(0)
      expect(Lich::Common::CLI::CLIConversion).not_to have_received(:convert)
      expect(cli_password).not_to have_received(:add_account)
    end

    it 'exits 1 without reading the password, converting legacy entries or adding the account when --frontend has no value' do
      allow(Lich::Common::CLI::CLIConversion).to receive(:conversion_needed?).and_return(true)
      pipe = StringIO.new("piped-secret\n")

      expect(run_add_account(['--add-account', 'DOUG', '--frontend', '--password-stdin'], stdin: pipe)).to eq(1)
      expect($stdout.string).to include('error: --frontend requires a value')
      expect(pipe.pos).to eq(0)
      expect(Lich::Common::CLI::CLIConversion).not_to have_received(:convert)
      expect(cli_password).not_to have_received(:add_account)
    end

    it 'exits 1 without adding the account when ACCOUNT is missing and a flag takes its place' do
      expect(run_add_account(['--add-account', '--frontend', 'wizard'], stdin: StringIO.new)).to eq(1)
      expect(cli_password).not_to have_received(:add_account)
    end

    it 'exits 1 when ACCOUNT is missing' do
      expect(run_add_account(['-aa'], stdin: StringIO.new)).to eq(1)
      expect(cli_password).not_to have_received(:add_account)
    end
  end

  describe '.handle_refresh_characters' do
    before do
      allow(Lich::Common::Authentication::CLIPassword).to receive(:refresh_characters).and_return(0)
    end

    it 'passes an explicit valid --frontend through' do
      stub_const('ARGV', ['--refresh-characters', 'DOUG', '--frontend', 'wizard'])

      expect { described_class.handle_refresh_characters }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).to have_received(:refresh_characters)
        .with('DOUG', 'wizard', game_codes: nil, prune: false)
    end

    it 'passes nil when --frontend is omitted' do
      stub_const('ARGV', ['--refresh-characters', 'DOUG'])

      expect { described_class.handle_refresh_characters }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).to have_received(:refresh_characters)
        .with('DOUG', nil, game_codes: nil, prune: false)
    end

    it 'exits 1 without authenticating when --frontend has no value' do
      stub_const('ARGV', ['--refresh-characters', 'DOUG', '--frontend'])

      expect { described_class.handle_refresh_characters }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).not_to have_received(:refresh_characters)
    end

    it 'exits 1 without authenticating when --frontend is followed by another flag' do
      stub_const('ARGV', ['--refresh-characters', 'DOUG', '--frontend', '--other-flag'])

      expect { described_class.handle_refresh_characters }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).not_to have_received(:refresh_characters)
    end

    it 'exits 1 without authenticating when --frontend is not a recognized frontend' do
      stub_const('ARGV', ['--refresh-characters', 'DOUG', '--frontend', 'bogus'])

      expect { described_class.handle_refresh_characters }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).not_to have_received(:refresh_characters)
    end

    it 'exits 1 without authenticating when ACCOUNT is missing' do
      stub_const('ARGV', ['--refresh-characters'])

      expect { described_class.handle_refresh_characters }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).not_to have_received(:refresh_characters)
    end

    it 'exits 1 without authenticating when ACCOUNT is missing and a flag takes its place' do
      stub_const('ARGV', ['--refresh-characters', '--frontend', 'wizard'])

      expect { described_class.handle_refresh_characters }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).not_to have_received(:refresh_characters)
    end

    it 'passes a single --game-code through as a one-element list' do
      stub_const('ARGV', ['--refresh-characters', 'DOUG', '--game-code', 'DR'])

      expect { described_class.handle_refresh_characters }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).to have_received(:refresh_characters)
        .with('DOUG', nil, game_codes: ['DR'], prune: false)
    end

    it 'splits a comma-separated --game-code list, dropping spaces and duplicates' do
      stub_const('ARGV', ['--refresh-characters', 'DOUG', '--game-code', 'DR, DRF,DR', '--frontend', 'wizard'])

      expect { described_class.handle_refresh_characters }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).to have_received(:refresh_characters)
        .with('DOUG', 'wizard', game_codes: %w[DR DRF], prune: false)
    end

    ['ZZ', 'DR,ZZ', 'DR,', ',DR', 'GSX'].each do |value|
      it "exits 1 without authenticating when --game-code is #{value.inspect}" do
        stub_const('ARGV', ['--refresh-characters', 'DOUG', '--game-code', value])

        expect {
          expect { described_class.handle_refresh_characters }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        }.to output(/Invalid value for --game-code: #{Regexp.escape(value)}/).to_stdout
        expect(Lich::Common::Authentication::CLIPassword).not_to have_received(:refresh_characters)
      end
    end

    it 'passes prune: true when --prune is given' do
      stub_const('ARGV', ['--refresh-characters', 'DOUG', '--prune', '--game-code', 'DR'])

      expect { described_class.handle_refresh_characters }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).to have_received(:refresh_characters)
        .with('DOUG', nil, game_codes: ['DR'], prune: true)
    end

    it 'exits 1 without authenticating when --game-code has no value' do
      stub_const('ARGV', ['--refresh-characters', 'DOUG', '--game-code'])

      expect {
        expect { described_class.handle_refresh_characters }.to raise_error(SystemExit)
      }.to output(/--game-code requires a value/).to_stdout
      expect(Lich::Common::Authentication::CLIPassword).not_to have_received(:refresh_characters)
    end
  end

  describe '.handle_add_character' do
    before do
      allow(Lich::Common::Authentication::CLIPassword).to receive(:add_character).and_return(0)
    end

    it 'passes explicit valid --game-code and --frontend through' do
      stub_const('ARGV', ['--add-character', 'DOUG', 'Newchar', '--game-code', 'GS3', '--frontend', 'avalon'])

      expect { described_class.handle_add_character }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).to have_received(:add_character)
        .with('DOUG', 'Newchar', game_code: 'GS3', frontend: 'avalon')
    end

    it 'exits 1 without adding a character when --game-code is omitted' do
      stub_const('ARGV', ['--add-character', 'DOUG', 'Newchar'])

      expect { described_class.handle_add_character }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).not_to have_received(:add_character)
    end

    it 'exits 1 without adding a character when --game-code is not a recognized code' do
      stub_const('ARGV', ['--add-character', 'DOUG', 'Newchar', '--game-code', 'ZZ'])

      expect { described_class.handle_add_character }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).not_to have_received(:add_character)
    end

    it 'exits 1 without adding a character when --frontend is not a recognized frontend' do
      stub_const('ARGV', ['--add-character', 'DOUG', 'Newchar', '--game-code', 'DR', '--frontend', 'bogus'])

      expect { described_class.handle_add_character }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).not_to have_received(:add_character)
    end

    # GSX is a retired Simutronics instance kept only for normalizing entries stored
    # before its retirement; LoginHelpers.valid_game_code? rejects it, and persisting
    # it would yield a record whose game_name is 'Unknown'.
    it 'exits 1 without adding a character for a retired game code' do
      stub_const('ARGV', ['--add-character', 'DOUG', 'Newchar', '--game-code', 'GSX'])

      expect { described_class.handle_add_character }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).not_to have_received(:add_character)
    end

    it 'accepts every game code the login validator accepts' do
      Lich::Common::Authentication::LoginHelpers::VALID_GAME_CODES.each do |code|
        stub_const('ARGV', ['--add-character', 'DOUG', 'Newchar', '--game-code', code])

        expect { described_class.handle_add_character }.to raise_error(SystemExit)
        expect(Lich::Common::Authentication::CLIPassword).to have_received(:add_character)
          .with('DOUG', 'Newchar', game_code: code, frontend: nil)
      end
    end

    it 'exits 1 without adding a character when CHAR_NAME is missing and a flag takes its place' do
      stub_const('ARGV', ['--add-character', 'DOUG', '--game-code', 'DR'])

      expect { described_class.handle_add_character }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).not_to have_received(:add_character)
    end

    it 'exits 1 without adding a character when ACCOUNT is missing and a flag takes its place' do
      stub_const('ARGV', ['--add-character', '--game-code', 'DR', 'Newchar'])

      expect { described_class.handle_add_character }.to raise_error(SystemExit)
      expect(Lich::Common::Authentication::CLIPassword).not_to have_received(:add_character)
    end
  end

  describe '.handle_web_login_test' do
    let(:saved_entries) do
      [{ user_id: 'DOUG', password: 'secret', char_name: 'Raiyen', game_code: 'DRT' }]
    end

    before do
      allow(Lich::Common::Authentication::EntryStore).to receive(:load_saved_entries).and_return(saved_entries)
    end

    it 'authenticates via Web using the password from the saved entry, not ARGV' do
      allow(Lich::Common::Authentication::WebLogin).to receive(:auth_with_timeout).and_return('gamehost' => 'h', 'gameport' => 'p', 'key' => 'k')
      stub_const('ARGV', ['--web-login-test', 'DOUG', 'Raiyen', '--game-code', 'DRT'])

      expect { described_class.handle_web_login_test }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
      expect(Lich::Common::Authentication::WebLogin).to have_received(:auth_with_timeout)
        .with(account: 'DOUG', password: 'secret', character: 'Raiyen', game_code: 'DRT')
    end

    it 'never prints the live one-time KEY (a real usable credential) to stdout' do
      allow(Lich::Common::Authentication::WebLogin).to receive(:auth_with_timeout)
        .and_return('gamehost' => 'h', 'gameport' => 'p', 'key' => 'super-secret-key-value')
      stub_const('ARGV', ['--web-login-test', 'DOUG', 'Raiyen', '--game-code', 'DRT'])

      expect { described_class.handle_web_login_test }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
      expect($stdout.string).not_to include('super-secret-key-value')
      expect($stdout.string).to include('KEY=[scrubbed]')
      expect($stdout.string).to include('GAMEHOST=h') # non-secret fields still shown
    end

    it 'exits 1 and reports the error code on authentication failure' do
      error = Lich::Common::Authentication::WebLogin::AuthenticationError.new('LOGIN_FAILED')
      allow(Lich::Common::Authentication::WebLogin).to receive(:auth_with_timeout).and_raise(error)
      stub_const('ARGV', ['--web-login-test', 'DOUG', 'Raiyen', '--game-code', 'DRT'])

      expect { described_class.handle_web_login_test }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      expect($stdout.string).to include('LOGIN_FAILED')
    end

    it 'exits 1 without authenticating when the account is not in the saved entries' do
      stub_const('ARGV', ['--web-login-test', 'NOBODY', 'Raiyen', '--game-code', 'DRT'])
      allow(Lich::Common::Authentication::WebLogin).to receive(:auth_with_timeout)

      expect { described_class.handle_web_login_test }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      expect(Lich::Common::Authentication::WebLogin).not_to have_received(:auth_with_timeout)
    end

    it 'exits 1 without authenticating when --game-code is missing' do
      stub_const('ARGV', ['--web-login-test', 'DOUG', 'Raiyen'])
      allow(Lich::Common::Authentication::WebLogin).to receive(:auth_with_timeout)

      expect { described_class.handle_web_login_test }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      expect(Lich::Common::Authentication::WebLogin).not_to have_received(:auth_with_timeout)
    end

    it 'exits 1 without authenticating when --game-code is not a recognized code' do
      stub_const('ARGV', ['--web-login-test', 'DOUG', 'Raiyen', '--game-code', 'ZZ'])
      allow(Lich::Common::Authentication::WebLogin).to receive(:auth_with_timeout)

      expect { described_class.handle_web_login_test }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      expect(Lich::Common::Authentication::WebLogin).not_to have_received(:auth_with_timeout)
    end
  end

  # Shared by the commands that read a secret: a stand-in terminal, a
  # replaceable $stdin, and a runner that returns the handler's exit status.
  shared_context 'with a replaceable stdin' do
    let(:cli_password) { Lich::Common::Authentication::CLIPassword }

    # Stands in for a terminal: io/console's IO#getpass reads one line with
    # echo off and returns it without the line ending, or nil at end-of-input.
    let(:terminal) do
      Class.new do
        attr_reader :reads, :shown_at_read

        def initialize(*lines)
          @lines = lines
          @reads = 0
          @shown_at_read = []
        end

        # Runs the block with echo off, as the reader does around its
        # prompt; getpass fails outside it.
        include HiddenTerminalGuard

        def tty? = true

        # Discards type-ahead; the reader calls it before showing its prompt.
        def iflush; end

        # Takes no prompt: the reader prints its own, because io/console
        # would send a passed prompt to $stderr. Records what the terminal
        # showed by the time each hidden read began.
        def getpass
          require_hidden!
          @reads += 1
          @shown_at_read << $stdout.string.dup
          @lines.shift
        end

        def gets
          raise 'a terminal password must be read with getpass, not gets'
        end
      end
    end

    around do |example|
      original_stdin = $stdin
      example.run
    ensure
      $stdin = original_stdin
    end

    def run_handler(handler, argv, stdin:)
      stub_const('ARGV', argv)
      $stdin = stdin
      status = nil
      expect { described_class.public_send(handler) }.to raise_error(SystemExit) { |e| status = e.status }
      status
    end

    def expect_command_line_refusal(name)
      expect($stdout.string).to include("error: #{name} on the command line is no longer accepted")
      expect($stdout.string).to include('--password-stdin')
    end
  end

  describe '.handle_change_account_password' do
    include_context 'with a replaceable stdin'

    before { allow(cli_password).to receive(:change_account_password).and_return(0) }

    context 'with a terminal prompt' do
      it 'prompts twice without echo and passes the typed password through, whitespace intact' do
        tty = terminal.new(' new pass ', ' new pass ')

        expect(run_handler(:handle_change_account_password, ['-cap', 'DOUG'], stdin: tty)).to eq(0)
        expect(tty.reads).to eq(2)
        expect(tty.shown_at_read).to eq(['New password: ', "New password: \nConfirm new password: "])
        expect($stdout.string).to eq("New password: \nConfirm new password: \n")
        expect(cli_password).to have_received(:change_account_password).with('DOUG', ' new pass ')
      end

      it 'exits 1 without changing anything when the confirmation differs' do
        expect(run_handler(:handle_change_account_password, ['-cap', 'DOUG'], stdin: terminal.new('one', 'two'))).to eq(1)
        expect($stdout.string).to include('Passwords do not match')
        expect($stdout.string).not_to include('one', 'two')
        expect(cli_password).not_to have_received(:change_account_password)
      end

      it 'exits 1 when the typed password is empty' do
        expect(run_handler(:handle_change_account_password, ['-cap', 'DOUG'], stdin: terminal.new(''))).to eq(1)
        expect($stdout.string).to include('Password cannot be empty')
        expect(cli_password).not_to have_received(:change_account_password)
      end
    end

    context 'with --password-stdin' do
      it 'reads one line, keeps surrounding spaces, and asks for no confirmation' do
        pipe = StringIO.new("  pass word \r\nsecond line\n")

        expect(run_handler(:handle_change_account_password, ['--change-account-password', 'DOUG', '--password-stdin'], stdin: pipe)).to eq(0)
        expect(cli_password).to have_received(:change_account_password).with('DOUG', '  pass word ')
        expect(pipe.gets).to eq("second line\n")
        expect($stdout.string).to be_empty
      end

      it 'shows the prompt when stdin is a terminal, and still asks once' do
        tty = terminal.new('typed pass')

        expect(run_handler(:handle_change_account_password, ['-cap', 'DOUG', '--password-stdin'], stdin: tty)).to eq(0)
        expect(tty.reads).to eq(1)
        expect($stdout.string).to eq("New password: \n")
        expect(cli_password).to have_received(:change_account_password).with('DOUG', 'typed pass')
      end

      it 'exits 1 at end-of-input' do
        expect(run_handler(:handle_change_account_password, ['-cap', 'DOUG', '--password-stdin'], stdin: StringIO.new(''))).to eq(1)
        expect($stdout.string).to include('Unable to read password')
        expect(cli_password).not_to have_received(:change_account_password)
      end
    end

    context 'with no terminal and no --password-stdin' do
      it 'exits 1 without reading the pipe and points at --password-stdin' do
        pipe = StringIO.new("unrelated bytes\n")

        expect(run_handler(:handle_change_account_password, ['-cap', 'DOUG'], stdin: pipe)).to eq(1)
        expect(pipe.pos).to eq(0)
        expect($stdout.string).to include('--password-stdin')
        expect(cli_password).not_to have_received(:change_account_password)
      end
    end

    context 'with a password on the command line (no longer accepted)' do
      it 'exits 1 without reading stdin or changing anything, and never echoes it' do
        pipe = StringIO.new("piped\n")

        expect(run_handler(:handle_change_account_password, ['-cap', 'DOUG', 's3cret-value'], stdin: pipe)).to eq(1)
        expect_command_line_refusal('NEWPASSWORD')
        expect($stdout.string).not_to include('s3cret-value')
        expect(pipe.pos).to eq(0)
        expect(cli_password).not_to have_received(:change_account_password)
      end

      it 'refuses it alongside --password-stdin without reading stdin' do
        pipe = StringIO.new("piped\n")

        expect(run_handler(:handle_change_account_password, ['-cap', 'DOUG', 'secret', '--password-stdin'], stdin: pipe)).to eq(1)
        expect_command_line_refusal('NEWPASSWORD')
        expect(pipe.pos).to eq(0)
        expect(cli_password).not_to have_received(:change_account_password)
      end

      it 'refuses an empty password' do
        expect(run_handler(:handle_change_account_password, ['-cap', 'DOUG', ''], stdin: StringIO.new)).to eq(1)
        expect_command_line_refusal('NEWPASSWORD')
        expect(cli_password).not_to have_received(:change_account_password)
      end
    end

    it 'exits 1 when ACCOUNT is missing or a flag takes its place' do
      [['-cap'], ['-cap', '--password-stdin']].each do |argv|
        expect(run_handler(:handle_change_account_password, argv, stdin: StringIO.new("pw\n"))).to eq(1)
      end
      expect(cli_password).not_to have_received(:change_account_password)
    end
  end

  describe '.handle_change_master_password' do
    include_context 'with a replaceable stdin'

    before { allow(cli_password).to receive(:change_master_password).and_return(0) }

    context 'with a terminal prompt' do
      it 'prompts for the current password only and leaves the new one to be asked after it is checked' do
        tty = terminal.new(' current ')

        expect(run_handler(:handle_change_master_password, ['--change-master-password'], stdin: tty)).to eq(0)
        expect(tty.reads).to eq(1)
        expect($stdout.string).to eq("Current master password: \n")
        expect(cli_password).to have_received(:change_master_password).with(' current ', nil)
      end

      it 'exits 1 when the prompt hits end-of-input' do
        expect(run_handler(:handle_change_master_password, ['-cmp'], stdin: terminal.new(nil))).to eq(1)
        expect(cli_password).not_to have_received(:change_master_password)
      end
    end

    context 'with --password-stdin' do
      it 'reads the current password from the first line and the new one from the second' do
        pipe = StringIO.new(" old pass \nnew-master-pass\nthird\n")

        expect(run_handler(:handle_change_master_password, ['-cmp', '--password-stdin'], stdin: pipe)).to eq(0)
        expect(cli_password).to have_received(:change_master_password).with(' old pass ', 'new-master-pass')
        expect(pipe.gets).to eq("third\n")
        expect($stdout.string).to be_empty
      end

      it 'names each line it is waiting for when stdin is a terminal' do
        tty = terminal.new('old pass', 'new-master-pass')

        expect(run_handler(:handle_change_master_password, ['-cmp', '--password-stdin'], stdin: tty)).to eq(0)
        expect($stdout.string).to eq("Current master password: \nNew master password: \n")
        expect(cli_password).to have_received(:change_master_password).with('old pass', 'new-master-pass')
      end

      it 'exits 1 when the second line is missing, and says which lines are read' do
        expect(run_handler(:handle_change_master_password, ['-cmp', '--password-stdin'], stdin: StringIO.new("old pass\n"))).to eq(1)
        expect($stdout.string).to include('Unable to read password')
        expect($stdout.string).to include('first line of stdin and the new one from the second')
        expect(cli_password).not_to have_received(:change_master_password)
      end
    end

    context 'with no terminal and no --password-stdin' do
      it 'exits 1 without reading the pipe' do
        pipe = StringIO.new("unrelated bytes\n")

        expect(run_handler(:handle_change_master_password, ['-cmp'], stdin: pipe)).to eq(1)
        expect(pipe.pos).to eq(0)
        expect($stdout.string).to include('--password-stdin')
        expect(cli_password).not_to have_received(:change_master_password)
      end
    end

    context 'with passwords on the command line (no longer accepted)' do
      it 'exits 1 without reading stdin or changing anything, and never echoes either password' do
        pipe = StringIO.new("a\nb\n")

        expect(run_handler(:handle_change_master_password, ['--change-master-password', 'oldpass', 'newpass'], stdin: pipe)).to eq(1)
        expect_command_line_refusal('OLDPASSWORD')
        expect($stdout.string).not_to include('oldpass', 'newpass')
        expect(pipe.pos).to eq(0)
        expect(cli_password).not_to have_received(:change_master_password)
      end

      it 'refuses OLDPASSWORD alone, and alongside --password-stdin' do
        [['-cmp', 'oldpass'], ['-cmp', 'oldpass', '--password-stdin']].each do |argv|
          expect(run_handler(:handle_change_master_password, argv, stdin: StringIO.new("a\nb\n"))).to eq(1)
        end
        expect_command_line_refusal('OLDPASSWORD')
        expect(cli_password).not_to have_received(:change_master_password)
      end
    end
  end

  describe '.handle_recover_master_password' do
    include_context 'with a replaceable stdin'

    before { allow(cli_password).to receive(:recover_master_password).and_return(0) }

    it 'passes nil when no password is given, deferring to the hidden prompt' do
      expect(run_handler(:handle_recover_master_password, ['--recover-master-password'], stdin: StringIO.new)).to eq(0)
      expect(cli_password).to have_received(:recover_master_password).with(nil)
      expect($stdout.string).to be_empty
    end

    it 'reads one line with --password-stdin, edge spaces intact' do
      expect(run_handler(:handle_recover_master_password, ['-rmp', '--password-stdin'], stdin: StringIO.new(" padded \n"))).to eq(0)
      expect(cli_password).to have_received(:recover_master_password).with(' padded ')
    end

    it 'prints no prompt for a piped line, and shows one when stdin is a terminal' do
      expect(run_handler(:handle_recover_master_password, ['-rmp', '--password-stdin'], stdin: StringIO.new("piped\n"))).to eq(0)
      expect($stdout.string).to be_empty

      expect(run_handler(:handle_recover_master_password, ['-rmp', '--password-stdin'], stdin: terminal.new('typed'))).to eq(0)
      expect($stdout.string).to eq("Enter master password: \n")
      expect(cli_password).to have_received(:recover_master_password).with('typed')
    end

    it 'exits 1 at end-of-input with --password-stdin' do
      expect(run_handler(:handle_recover_master_password, ['-rmp', '--password-stdin'], stdin: StringIO.new(''))).to eq(1)
      expect(cli_password).not_to have_received(:recover_master_password)
    end

    it 'exits 1 for a password on the command line, never echoing it' do
      expect(run_handler(:handle_recover_master_password, ['-rmp', 'recoveredpass'], stdin: StringIO.new)).to eq(1)
      expect_command_line_refusal('PASSWORD')
      expect($stdout.string).not_to include('recoveredpass')
      expect(cli_password).not_to have_received(:recover_master_password)
    end

    it 'refuses a command-line password alongside --password-stdin without reading stdin' do
      pipe = StringIO.new("x\n")

      expect(run_handler(:handle_recover_master_password, ['-rmp', 'recoveredpass', '--password-stdin'], stdin: pipe)).to eq(1)
      expect_command_line_refusal('PASSWORD')
      expect(pipe.pos).to eq(0)
      expect(cli_password).not_to have_received(:recover_master_password)
    end
  end

  describe '.handle_convert_entries' do
    before do
      allow(Lich::Common::CLI::CLIConversion).to receive(:convert).and_return(true)
    end

    %w[plaintext standard].each do |mode|
      it "converts to #{mode} mode without prompting for a master password" do
        stub_const('ARGV', ['--convert-entries', mode])

        expect { described_class.handle_convert_entries }.to raise_error(SystemExit)
        expect(Lich::Common::CLI::CLIConversion).to have_received(:convert).with(DATA_DIR, mode)
      end
    end

    it 'exits 1 without converting when the mode is missing' do
      stub_const('ARGV', ['--convert-entries'])

      expect { described_class.handle_convert_entries }.to raise_error(SystemExit)
      expect(Lich::Common::CLI::CLIConversion).not_to have_received(:convert)
    end

    it 'exits 1 without converting when the mode is not recognized' do
      stub_const('ARGV', ['--convert-entries', 'bogus'])

      expect { described_class.handle_convert_entries }.to raise_error(SystemExit)
      expect(Lich::Common::CLI::CLIConversion).not_to have_received(:convert)
    end

    context 'when converting to enhanced mode' do
      before do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:prompt_and_confirm_password)
          .and_return('newmasterpass')
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password).and_return(true)
      end

      it 'prompts for and stores a master password before converting' do
        stub_const('ARGV', ['--convert-entries', 'enhanced'])

        expect { described_class.handle_convert_entries }.to raise_error(SystemExit)
        expect(Lich::Common::Authentication::CLIPassword).to have_received(:prompt_and_confirm_password)
        expect(Lich::Common::GUI::MasterPasswordManager).to have_received(:store_master_password)
          .with('newmasterpass')
        expect(Lich::Common::CLI::CLIConversion).to have_received(:convert).with(DATA_DIR, 'enhanced')
      end

      it 'exits 1 without converting when password confirmation is cancelled at a terminal' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:prompt_and_confirm_password).and_return(nil)
        allow(Lich::Common::Authentication::CLIPassword).to receive(:master_password_prompt_available?).and_return(true)
        stub_const('ARGV', ['--convert-entries', 'enhanced'])

        expect { described_class.handle_convert_entries }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        expect($stdout.string).to include('error: Master password creation cancelled')
        expect(Lich::Common::GUI::MasterPasswordManager).not_to have_received(:store_master_password)
        expect(Lich::Common::CLI::CLIConversion).not_to have_received(:convert)
      end

      it 'exits 1 without converting, and without calling it a cancellation, when there is no terminal' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:prompt_and_confirm_password).and_return(nil)
        allow(Lich::Common::Authentication::CLIPassword).to receive(:master_password_prompt_available?).and_return(false)
        stub_const('ARGV', ['--convert-entries', 'enhanced'])

        expect { described_class.handle_convert_entries }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        expect($stdout.string).not_to include('cancelled')
        expect(Lich::Common::CLI::CLIConversion).not_to have_received(:convert)
      end

      context 'with --password-stdin' do
        around do |example|
          original_stdin = $stdin
          example.run
        ensure
          $stdin = original_stdin
        end

        it 'reads the new master password from one line instead of prompting' do
          $stdin = StringIO.new("piped-master-pass\n")
          stub_const('ARGV', ['--convert-entries', 'enhanced', '--password-stdin'])

          expect { described_class.handle_convert_entries }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
          expect(Lich::Common::Authentication::CLIPassword).not_to have_received(:prompt_and_confirm_password)
          expect(Lich::Common::GUI::MasterPasswordManager).to have_received(:store_master_password).with('piped-master-pass')
          expect(Lich::Common::CLI::CLIConversion).to have_received(:convert).with(DATA_DIR, 'enhanced')
        end

        it 'refuses a piped password the new-master-password rule refuses, storing nothing' do
          [" padded-secret\n", "short\n"].each do |line|
            $stdin = StringIO.new(line)
            stub_const('ARGV', ['--convert-entries', 'enhanced', '--password-stdin'])

            expect { described_class.handle_convert_entries }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
          end
          expect($stdout.string).to include('cannot begin or end with whitespace', 'must be at least')
          expect($stdout.string).not_to include('padded-secret')
          expect(Lich::Common::GUI::MasterPasswordManager).not_to have_received(:store_master_password)
          expect(Lich::Common::CLI::CLIConversion).not_to have_received(:convert)
        end

        it 'exits 1 at end-of-input' do
          $stdin = StringIO.new('')
          stub_const('ARGV', ['--convert-entries', 'enhanced', '--password-stdin'])

          expect { described_class.handle_convert_entries }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
          expect(Lich::Common::CLI::CLIConversion).not_to have_received(:convert)
        end
      end

      it 'exits 1 without converting when storing the password in the keychain fails' do
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password).and_return(false)
        stub_const('ARGV', ['--convert-entries', 'enhanced'])

        expect { described_class.handle_convert_entries }.to raise_error(SystemExit)
        expect(Lich::Common::CLI::CLIConversion).not_to have_received(:convert)
      end
    end

    it 'exits 1 when the underlying conversion fails' do
      allow(Lich::Common::CLI::CLIConversion).to receive(:convert).and_return(false)
      stub_const('ARGV', ['--convert-entries', 'plaintext'])

      expect { described_class.handle_convert_entries }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
    end
  end

  describe '.handle_change_encryption_mode' do
    let(:mode_change) { Lich::Common::CLI::EncryptionModeChange }

    before do
      allow(mode_change).to receive(:change_mode).and_return(0)
    end

    it 'passes the mode as a symbol through' do
      stub_const('ARGV', ['--change-encryption-mode', 'enhanced'])

      expect { described_class.handle_change_encryption_mode }.to raise_error(SystemExit)
      expect(mode_change).to have_received(:change_mode).with(:enhanced, password_stdin: false)
      expect($stdout.string).to be_empty
    end

    it 'tells change_mode to read stdin when --password-stdin is given' do
      stub_const('ARGV', ['-cem', 'enhanced', '--password-stdin'])

      expect { described_class.handle_change_encryption_mode }.to raise_error(SystemExit)
      expect(mode_change).to have_received(:change_mode).with(:enhanced, password_stdin: true)
    end

    %w[--master-password -mp].each do |flag|
      it "exits 1 for #{flag} without changing mode, never echoing its value" do
        stub_const('ARGV', ['--change-encryption-mode', 'enhanced', flag, 's3cret-value'])

        expect { described_class.handle_change_encryption_mode }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        expect($stdout.string).to include("error: #{flag} is no longer accepted")
        expect($stdout.string).to include('--password-stdin')
        expect($stdout.string).not_to include('s3cret-value')
        expect(mode_change).not_to have_received(:change_mode)
      end
    end

    it 'exits 1 for --master-password alongside --password-stdin without changing mode' do
      stub_const('ARGV', ['-cem', 'enhanced', '--master-password', 'secret', '--password-stdin'])

      expect { described_class.handle_change_encryption_mode }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      expect($stdout.string).to include('error: --master-password is no longer accepted')
      expect(mode_change).not_to have_received(:change_mode)
    end

    it 'accepts the -cem short flag' do
      stub_const('ARGV', ['-cem', 'standard'])

      expect { described_class.handle_change_encryption_mode }.to raise_error(SystemExit)
      expect(mode_change).to have_received(:change_mode).with(:standard, password_stdin: false)
    end

    it 'exits 1 without changing mode when MODE is missing, and shows the new usage' do
      stub_const('ARGV', ['--change-encryption-mode'])

      expect { described_class.handle_change_encryption_mode }.to raise_error(SystemExit)
      expect($stdout.string).to include('--change-encryption-mode MODE [--password-stdin]')
      expect($stdout.string).not_to include('--master-password')
      expect(mode_change).not_to have_received(:change_mode)
    end
  end
end
