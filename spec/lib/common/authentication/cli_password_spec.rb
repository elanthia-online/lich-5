# frozen_string_literal: true

require 'rspec'
require 'stringio'
require 'tempfile'
require 'tmpdir'
require 'yaml'
require 'fileutils'

# Define DATA_DIR before requiring source files
require_relative '../../../support/data_dir'
require_relative '../../../support/hidden_terminal'

# Load login_spec_helper FIRST - it sets up Lich::Util and other mocks
# before any source files are required
require_relative '../../../login_spec_helper'

# Now require the source file (after mocks are in place)
require_relative '../../../../lib/common/authentication/cli_password'

# Add any additional mock methods needed for these tests
module Lich
  class << self
    attr_accessor :datadir

    def msgbox(message); end
  end
end

# Extend GUI mocks with additional methods needed for CLI password tests
module Lich
  module Common
    module GUI
      module PasswordCipher
        def self.encrypt(*_args, **_kwargs); end
        def self.decrypt(*_args, **_kwargs); end
      end unless defined?(Lich::Common::GUI::PasswordCipher)

      module MasterPasswordManager
        class << self
          def keychain_available?
            true
          end

          def retrieve_master_password
            nil
          end

          def store_master_password(_password)
            true
          end

          def validate_master_password(_password, _validation_test)
            true
          end

          def create_validation_test(_password)
            {}
          end
        end
      end unless defined?(Lich::Common::GUI::MasterPasswordManager)

      module AccountManager
        def self.convert_auth_data_to_characters(*_args)
          []
        end

        def self.add_or_update_account(*_args)
          true
        end
      end unless defined?(Lich::Common::GUI::AccountManager)
    end
  end
end

RSpec.describe Lich::Common::Authentication::CLIPassword do
  let(:temp_dir) { Dir.mktmpdir }
  let(:yaml_file) { File.join(temp_dir, 'entry.yaml') }

  before do
    # Mock Lich.datadir to use temp directory
    allow(Lich).to receive(:datadir).and_return(temp_dir)
    # Mock YamlState.yaml_file_path
    allow(Lich::Common::Authentication::EntryStore).to receive(:yaml_file_path).and_return(yaml_file)
    # All credential-store access is synthetic, including rollback snapshots.
    allow(Lich::Common::GUI::MasterPasswordManager).to receive(:retrieve_master_password).and_return(nil)
    allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password).and_return(false)
    allow(Lich::Common::GUI::MasterPasswordManager).to receive(:delete_master_password).and_return(false)
    # Mock keychain availability
    allow(Lich::Common::GUI::MasterPasswordManager).to receive(:keychain_available?).and_return(true)
  end

  after do
    FileUtils.rm_rf(temp_dir)
  end

  describe 'atomic CLI credential updates' do
    let(:manager) { Lich::Common::GUI::MasterPasswordManager }
    let(:cipher) { Lich::Common::GUI::PasswordCipher }
    let(:old_master) { 'SyntheticOldMaster123!' }
    let(:new_master) { 'SyntheticNewMaster456!' }
    let(:keychain) { { password: old_master } }
    let(:passwords) { { 'ALPHA' => 'SyntheticAlpha123!', 'BETA' => 'SyntheticBeta456!' } }
    let(:original_bytes) { File.binread(yaml_file) }

    before do
      allow(manager).to receive(:retrieve_master_password) { keychain[:password] }
      allow(manager).to receive(:store_master_password) { |value| keychain[:password] = value; true }
      allow(manager).to receive(:delete_master_password) { keychain[:password] = nil; true }
      accounts = passwords.to_h do |name, password|
        [name, { 'password' => cipher.encrypt(password, mode: :enhanced, master_password: old_master) }]
      end
      File.write(yaml_file, YAML.dump({
        'encryption_mode' => 'enhanced', 'accounts' => accounts,
        'master_password_validation_test' => manager.create_validation_test(old_master)
      }))
      File.chmod(0o600, yaml_file)
      original_bytes
    end

    # Assert both accounts remain readable, using the production cipher.
    # @param master [String] synthetic decryption password
    # @return [void]
    def expect_cli_passwords(master)
      data = YAML.safe_load_file(yaml_file)
      actual = data['accounts'].to_h do |name, account|
        [name, cipher.decrypt(account['password'], mode: :enhanced, master_password: master)]
      end
      expect(actual).to eq(passwords)
      expect(manager.validate_master_password(master, data['master_password_validation_test'])).to be(true)
    end

    it 'publishes both accounts and the matching keychain value on success' do
      expect(described_class.change_master_password(old_master, new_master)).to eq(0)
      expect(keychain[:password]).to eq(new_master)
      expect_cli_passwords(new_master)
      expect(File.stat(yaml_file).mode & 0o777).to eq(0o600) unless OS.windows?
    end

    it 'refuses a master-password update when the prior keychain state is unknown' do
      allow(manager).to receive(:retrieve_master_password).with(strict: true).and_raise(IOError, 'synthetic read failure')

      expect(described_class.change_master_password(old_master, new_master)).to eq(1)

      expect(manager).not_to have_received(:store_master_password)
      expect(manager).not_to have_received(:delete_master_password)
      expect(keychain[:password]).to eq(old_master)
      expect(File.binread(yaml_file)).to eq(original_bytes)
    end

    [nil, 'SyntheticStaleKeychain789!'].each do |previous|
      it "restores #{previous.nil? ? 'absent' : 'preexisting'} keychain state when publication fails" do
        keychain[:password] = previous
        allow(File).to receive(:rename).and_raise(IOError, 'synthetic publication failure')
        expect { expect(described_class.change_master_password(old_master, new_master)).to eq(1) }
          .not_to output(/success:/).to_stdout
        expect(keychain[:password]).to eq(previous)
        expect(File.binread(yaml_file)).to eq(original_bytes)
        expect_cli_passwords(old_master)
        expect(Dir.children(temp_dir)).to contain_exactly('entry.yaml', 'entry.yaml.lock')
      end
    end

    [:returns_false, :raise].each do |failure|
      it "restores a partially mutated keychain after a #{failure} store failure" do
        allow(manager).to receive(:store_master_password) do |value|
          keychain[:password] = value
          if value == new_master
            raise IOError, 'synthetic keychain failure' if failure == :raise
            false
          else
            true
          end
        end
        expect(described_class.change_master_password(old_master, new_master)).to eq(1)
        expect(keychain[:password]).to eq(old_master)
        expect(File.binread(yaml_file)).to eq(original_bytes)
        expect_cli_passwords(old_master)
      end
    end

    [:decrypt, :encrypt, :create_validation_test].each do |operation|
      it "leaves credentials untouched when #{operation} returns nil" do
        target = operation == :create_validation_test ? manager : cipher
        allow(target).to receive(operation).and_return(nil)
        expect(manager).not_to receive(:store_master_password)
        expect(described_class.change_master_password(old_master, new_master)).to eq(1)
        expect(File.binread(yaml_file)).to eq(original_bytes)
        expect(keychain[:password]).to eq(old_master)
      end
    end

    it 'reports manual recovery when keychain rollback also fails' do
      allow(File).to receive(:rename).and_raise(IOError, 'synthetic publication failure')
      allow(manager).to receive(:store_master_password) do |value|
        next false if value == old_master
        keychain[:password] = value
        true
      end
      expect { expect(described_class.change_master_password(old_master, new_master)).to eq(1) }
        .to output(/manual keychain recovery is required/).to_stdout
      expect(File.binread(yaml_file)).to eq(original_bytes)
    end

    it 'preserves the account file and reports failure when a password update cannot publish' do
      allow(File).to receive(:rename).and_raise(IOError, 'synthetic publication failure')
      expect { expect(described_class.change_account_password('ALPHA', 'SyntheticUpdated123!')).to eq(1) }
        .not_to output(/success:/).to_stdout
      expect(File.binread(yaml_file)).to eq(original_bytes)
      expect_cli_passwords(old_master)
    end

    it 'rejects failed account encryption without publishing nil' do
      allow(cipher).to receive(:encrypt).and_return(nil)
      expect(described_class.change_account_password('ALPHA', 'SyntheticUpdated123!')).to eq(1)
      expect(File.binread(yaml_file)).to eq(original_bytes)
    end
  end

  describe '.change_account_password' do
    context 'with plaintext mode' do
      before do
        yaml_data = {
          'encryption_mode' => 'plaintext',
          'accounts'        => {
            'DOUG' => {
              'password' => 'oldpassword',
              'username' => 'DOUG'
            }
          }
        }
        File.write(yaml_file, YAML.dump(yaml_data))
        # Mock validation to pass for non-recovery tests
        allow(Lich::Common::Authentication::CLIPassword).to receive(:validate_master_password_available).and_return(true)
      end

      it 'changes account password in plaintext mode' do
        exit_code = Lich::Common::Authentication::CLIPassword.change_account_password('DOUG', 'newpassword')
        expect(exit_code).to eq(0)

        yaml_data = YAML.load_file(yaml_file)
        expect(yaml_data['accounts']['DOUG']['password']).to eq('newpassword')
      end

      it 'returns 2 when account not found' do
        exit_code = Lich::Common::Authentication::CLIPassword.change_account_password('NONEXISTENT', 'newpass')
        expect(exit_code).to eq(2)
      end

      it 'returns 2 when yaml file does not exist' do
        File.delete(yaml_file)
        exit_code = Lich::Common::Authentication::CLIPassword.change_account_password('DOUG', 'newpass')
        expect(exit_code).to eq(2)
      end
    end

    context 'with standard encryption mode' do
      before do
        yaml_data = {
          'encryption_mode' => 'standard',
          'accounts'        => {
            'DOUG' => {
              'password' => 'encrypted_old_password',
              'username' => 'DOUG'
            }
          }
        }
        File.write(yaml_file, YAML.dump(yaml_data))
        # Mock validation to pass for non-recovery tests
        allow(Lich::Common::Authentication::CLIPassword).to receive(:validate_master_password_available).and_return(true)
      end

      it 'calls PasswordCipher.encrypt for standard mode' do
        allow(Lich::Common::GUI::PasswordCipher).to receive(:encrypt)
          .and_return('encrypted_new_password')

        Lich::Common::Authentication::CLIPassword.change_account_password('DOUG', 'newpassword')

        expect(Lich::Common::GUI::PasswordCipher).to have_received(:encrypt).with(
          'newpassword',
          mode: :standard,
          account_name: 'DOUG'
        )
      end

      it 'updates password field in standard mode' do
        allow(Lich::Common::GUI::PasswordCipher).to receive(:encrypt)
          .and_return('encrypted_new_password')

        Lich::Common::Authentication::CLIPassword.change_account_password('DOUG', 'newpassword')

        yaml_data = YAML.load_file(yaml_file)
        expect(yaml_data['accounts']['DOUG']['password']).to eq('encrypted_new_password')
      end

      it 'returns 0 on success' do
        allow(Lich::Common::GUI::PasswordCipher).to receive(:encrypt)
          .and_return('encrypted_new_password')

        exit_code = Lich::Common::Authentication::CLIPassword.change_account_password('DOUG', 'newpassword')
        expect(exit_code).to eq(0)
      end
    end

    context 'with enhanced encryption mode' do
      before do
        yaml_data = {
          'encryption_mode' => 'enhanced',
          'accounts'        => {
            'DOUG' => {
              'password' => 'encrypted_old_password',
              'username' => 'DOUG'
            }
          }
        }
        File.write(yaml_file, YAML.dump(yaml_data))
        # Mock validation to pass for non-recovery tests
        allow(Lich::Common::Authentication::CLIPassword).to receive(:validate_master_password_available).and_return(true)
      end

      it 'retrieves master password from keychain' do
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:retrieve_master_password)
          .and_return('master_password')
        allow(Lich::Common::GUI::PasswordCipher).to receive(:encrypt)
          .and_return('encrypted_new_password')

        Lich::Common::Authentication::CLIPassword.change_account_password('DOUG', 'newpassword')

        expect(Lich::Common::GUI::MasterPasswordManager).to have_received(:retrieve_master_password)
      end

      it 'returns 1 when master password not in keychain' do
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:retrieve_master_password)
          .and_return(nil)

        exit_code = Lich::Common::Authentication::CLIPassword.change_account_password('DOUG', 'newpassword')
        expect(exit_code).to eq(1)
      end

      it 'encrypts with master password from keychain' do
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:retrieve_master_password)
          .and_return('my_master_password')
        allow(Lich::Common::GUI::PasswordCipher).to receive(:encrypt)
          .and_return('encrypted_new_password')

        Lich::Common::Authentication::CLIPassword.change_account_password('DOUG', 'newpassword')

        expect(Lich::Common::GUI::PasswordCipher).to have_received(:encrypt).with(
          'newpassword',
          mode: :enhanced,
          account_name: 'DOUG',
          master_password: 'my_master_password'
        )
      end
    end

    context 'error handling' do
      before do
        yaml_data = {
          'encryption_mode' => 'plaintext',
          'accounts'        => { 'DOUG' => { 'password' => 'oldpassword' } }
        }
        File.write(yaml_file, YAML.dump(yaml_data))
        # Mock validation to pass for non-recovery tests
        allow(Lich::Common::Authentication::CLIPassword).to receive(:validate_master_password_available).and_return(true)
      end

      it 'returns 1 on general error' do
        allow(YAML).to receive(:safe_load_file).and_raise(StandardError.new('Write error'))

        exit_code = Lich::Common::Authentication::CLIPassword.change_account_password('DOUG', 'newpass')
        expect(exit_code).to eq(1)
      end

      it 'logs error message' do
        expect(Lich).to receive(:log).at_least(:once)

        Lich::Common::Authentication::CLIPassword.change_account_password('NONEXISTENT', 'newpass')
      end
    end
  end

  describe '.add_account' do
    before do
      yaml_data = {
        'encryption_mode' => 'plaintext',
        'accounts'        => {}
      }
      File.write(yaml_file, YAML.dump(yaml_data))
      # Mock validation to pass for non-recovery tests
      allow(Lich::Common::Authentication::CLIPassword).to receive(:validate_master_password_available).and_return(true)
    end

    it 'returns 1 when account already exists' do
      yaml_data = YAML.load_file(yaml_file)
      yaml_data['accounts']['DOUG'] = { 'password' => 'existing' }
      File.write(yaml_file, YAML.dump(yaml_data))

      exit_code = Lich::Common::Authentication::CLIPassword.add_account('DOUG', 'newpass')
      expect(exit_code).to eq(1)
    end

    it 'authenticates with game servers' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([
                      { char_name: 'Char1', game_code: 'GS3', game_name: 'GemStone IV' },
                      { char_name: 'Char2', game_code: 'GS3', game_name: 'GemStone IV' }
                    ])
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account)
        .and_return(true)

      Lich::Common::Authentication::CLIPassword.add_account('DOUG', 'password', 'wizard')

      expect(Lich::Common::Authentication).to have_received(:authenticate).with(
        account: 'DOUG',
        password: 'password',
        legacy: true
      )
    end

    it 'returns 2 when authentication fails' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return(nil)

      exit_code = Lich::Common::Authentication::CLIPassword.add_account('DOUG', 'wrongpass')
      expect(exit_code).to eq(2)
    end

    it 'returns 2 when no characters found' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([])

      exit_code = Lich::Common::Authentication::CLIPassword.add_account('DOUG', 'password')
      expect(exit_code).to eq(2)
    end

    it 'saves account with provided frontend' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Char1', game_code: 'GS3', game_name: 'GemStone IV' }])
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account)
        .and_return(true)

      Lich::Common::Authentication::CLIPassword.add_account('DOUG', 'password', 'stormfront')

      # Should call with frontend set
      expect(Lich::Common::GUI::AccountManager).to have_received(:add_or_update_account)
    end

    it 'returns 0 on success' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Char1', game_code: 'GS3', game_name: 'GemStone IV' }])
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account)
        .and_return(true)

      exit_code = Lich::Common::Authentication::CLIPassword.add_account('DOUG', 'password', 'wizard')
      expect(exit_code).to eq(0)
    end

    it 'returns 1 when AccountManager.add_or_update_account fails' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Char1', game_code: 'GS3', game_name: 'GemStone IV' }])
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account)
        .and_return(false)

      exit_code = Lich::Common::Authentication::CLIPassword.add_account('DOUG', 'password', 'wizard')
      expect(exit_code).to eq(1)
    end

    it 'reports the stormfront default it stored when no frontend is selected' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Newchar', game_code: 'DR', game_name: 'DragonRealms' }])
      allow(Lich::Common::Authentication::CLIPassword).to receive(:prompt_for_frontend).and_return(nil)
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account).and_return(true)
      allow(Lich::Common::GUI::AccountManager).to receive(:convert_auth_data_to_characters).and_call_original

      expect {
        Lich::Common::Authentication::CLIPassword.add_account('DOUG', 'password')
      }.to output(/note: No frontend selected - characters stored with frontend stormfront/).to_stdout

      expect(Lich::Common::GUI::AccountManager).to have_received(:add_or_update_account)
        .with(anything, 'DOUG', 'password', [hash_including(frontend: 'stormfront')])
    end

    it 'prints no frontend note when a frontend is provided' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Newchar', game_code: 'DR', game_name: 'DragonRealms' }])
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account).and_return(true)

      expect {
        Lich::Common::Authentication::CLIPassword.add_account('DOUG', 'password', 'wizard')
      }.not_to output(/note:/).to_stdout
    end

    it 'skips the frontend prompt and stores stormfront when prompt_frontend is false' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Newchar', game_code: 'DR', game_name: 'DragonRealms' }])
      allow(Lich::Common::Authentication::CLIPassword).to receive(:prompt_for_frontend)
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account).and_return(true)
      allow(Lich::Common::GUI::AccountManager).to receive(:convert_auth_data_to_characters).and_call_original

      expect {
        expect(Lich::Common::Authentication::CLIPassword.add_account('DOUG', 'password', nil, prompt_frontend: false)).to eq(0)
      }.to output(/note: No frontend selected - characters stored with frontend stormfront/).to_stdout

      expect(Lich::Common::Authentication::CLIPassword).not_to have_received(:prompt_for_frontend)
      expect(Lich::Common::GUI::AccountManager).to have_received(:add_or_update_account)
        .with(anything, 'DOUG', 'password', [hash_including(frontend: 'stormfront')])
    end

    it 'asks for the frontend when prompt_frontend is true and none is known' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Newchar', game_code: 'DR', game_name: 'DragonRealms' }])
      allow(Lich::Common::Authentication::CLIPassword).to receive(:prompt_for_frontend).and_return('wizard')
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account).and_return(true)
      allow(Lich::Common::GUI::AccountManager).to receive(:convert_auth_data_to_characters).and_call_original

      expect(Lich::Common::Authentication::CLIPassword.add_account('DOUG', 'password', nil, prompt_frontend: true)).to eq(0)

      expect(Lich::Common::Authentication::CLIPassword).to have_received(:prompt_for_frontend).once
      expect(Lich::Common::GUI::AccountManager).to have_received(:add_or_update_account)
        .with(anything, 'DOUG', 'password', [hash_including(frontend: 'wizard')])
    end

    it 'still uses an explicit frontend when prompt_frontend is false' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Newchar', game_code: 'DR', game_name: 'DragonRealms' }])
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account).and_return(true)
      allow(Lich::Common::GUI::AccountManager).to receive(:convert_auth_data_to_characters).and_call_original

      expect {
        Lich::Common::Authentication::CLIPassword.add_account('DOUG', 'password', 'wizard', prompt_frontend: false)
      }.not_to output(/note:/).to_stdout

      expect(Lich::Common::GUI::AccountManager).to have_received(:add_or_update_account)
        .with(anything, 'DOUG', 'password', [hash_including(frontend: 'wizard')])
    end
  end

  describe '.read_secret' do
    # io/console's IO#getpass contract: reads one line with echo off and returns
    # it without the line ending, or nil at end-of-input.
    let(:terminal) do
      Class.new do
        attr_reader :prompts, :events

        def initialize(line, output = nil)
          @line = line
          @output = output
          @prompts = []
          @events = []
        end

        def tty? = true

        # io/console's IO#noecho: runs the block with echo off. Records how
        # much of the prompt was shown when echo went off and came back on.
        def noecho
          @events << [:echo_off, @output&.string.to_s.dup]
          yield
        ensure
          @events << [:echo_on, @output&.string.to_s.dup]
        end

        # Discards type-ahead; records how much of the prompt was shown by then.
        def iflush
          @events << [:iflush, @output&.string.to_s.dup]
        end

        # A prompt passed here would go to $stderr, which Lich points at
        # the debug log, so callers must print their own and pass none.
        def getpass(prompt = nil)
          @events << [:getpass, @output&.string.to_s.dup]
          @prompts << prompt
          @line
        end

        def gets
          raise 'a terminal secret must be read with getpass, not gets'
        end
      end
    end

    let(:output) { StringIO.new }

    it 'turns echo off, discards type-ahead, shows the prompt, then reads' do
      # Records the flush with the terminal's events: with stdout piped, an
      # unflushed prompt would only appear after the password was read.
      screen = Class.new(StringIO) do
        attr_writer :events

        def flush
          @events << [:flush, string.dup]
          super
        end
      end.new
      tty = terminal.new('typed', screen)
      screen.events = tty.events

      described_class.read_secret('Password: ', from_stdin: false, input: tty, output: screen)

      expect(tty.events).to eq([[:echo_off, ''], [:iflush, ''], [:flush, 'Password: '], [:getpass, 'Password: '],
                                [:echo_on, 'Password: ']])
    end

    it 'puts back the SIGCONT handler it found once the read is done', if: Signal.list.key?('CONT') do
      sentinel = proc {}
      previous = Signal.trap('CONT', sentinel)

      described_class.read_secret('Password: ', from_stdin: false, input: terminal.new('typed'), output: output)

      expect(Signal.trap('CONT', previous)).to be(sentinel)
    end

    # U+FEFF and a non-ASCII letter, built from code points: the
    # AsciiOnlySource cop rejects them as literals or escapes.
    let(:bom) { [0xFEFF].pack('U') }
    let(:a_umlaut) { [0xE4].pack('U') }

    it 'removes a UTF-8 byte-order mark that Windows PowerShell 5.1 puts in front of a piped line' do
      pipe = StringIO.new("#{bom} secret \r\n".b)

      expect(described_class.read_secret('Password: ', from_stdin: true, input: pipe).b).to eq(' secret '.b)
    end

    it 'removes the byte-order mark from a UTF-8 tagged line, and only one of them' do
      pipe = StringIO.new("#{bom}#{bom}p#{a_umlaut}ss\n")

      secret = described_class.read_secret('Password: ', from_stdin: true, input: pipe)
      expect(secret).to eq("#{bom}p#{a_umlaut}ss")
      expect(secret.encoding).to eq(Encoding::UTF_8)
    end

    it 'keeps a byte-order mark that is not at the start' do
      pipe = StringIO.new("pw#{bom}\n")

      expect(described_class.read_secret('Password: ', from_stdin: true, input: pipe)).to eq("pw#{bom}")
    end

    it 'treats a line that is only a byte-order mark as empty' do
      expect { described_class.read_secret('Password: ', from_stdin: true, input: StringIO.new("#{bom}\n")) }
        .to raise_error(described_class::SecretInputError, /cannot be empty/)
    end

    it 'reads from a terminal with getpass, keeping surrounding spaces' do
      tty = terminal.new('  a b  ')

      expect(described_class.read_secret('Password: ', from_stdin: false, input: tty, output: output)).to eq('  a b  ')
    end

    it 'prints the prompt and the closing newline itself instead of handing the prompt to getpass' do
      tty = terminal.new('typed')

      described_class.read_secret('Password: ', from_stdin: false, input: tty, output: output)

      expect(tty.prompts).to eq([nil])
      expect(output.string).to eq("Password: \n")
      expect(output.string).not_to include('typed')
    end

    it 'ends the prompt line even at end-of-input' do
      expect { described_class.read_secret('Password: ', from_stdin: false, input: terminal.new(nil), output: output) }
        .to raise_error(described_class::SecretInputError)
      expect(output.string).to eq("Password: \n")
    end

    it 'prints nothing when reading a pipe' do
      described_class.read_secret('Password: ', from_stdin: true, input: StringIO.new("pw\n"), output: output)

      expect(output.string).to be_empty
    end

    it 'reads with getpass even when --password-stdin is given and stdin is a terminal' do
      tty = terminal.new('typed')

      expect(described_class.read_secret('Password: ', from_stdin: true, input: tty, output: output)).to eq('typed')
    end

    it 'reads one line from a pipe with --password-stdin, removing only the line ending' do
      pipe = StringIO.new(" \tsecret \r\nnext\n")

      expect(described_class.read_secret('Password: ', from_stdin: true, input: pipe)).to eq(" \tsecret ")
      expect(pipe.gets).to eq("next\n")
    end

    it 'refuses to read a pipe without --password-stdin, leaving it unread' do
      pipe = StringIO.new("unrelated\n")

      expect { described_class.read_secret('Password: ', from_stdin: false, input: pipe) }
        .to raise_error(described_class::SecretInputError, /--password-stdin/)
      expect(pipe.pos).to eq(0)
    end

    it 'raises at end-of-input on a pipe' do
      expect { described_class.read_secret('Password: ', from_stdin: true, input: StringIO.new('')) }
        .to raise_error(described_class::SecretInputError, /Unable to read password/)
    end

    it 'raises at end-of-input on a terminal' do
      expect { described_class.read_secret('Password: ', from_stdin: false, input: terminal.new(nil), output: output) }
        .to raise_error(described_class::SecretInputError, /Unable to read password/)
    end

    it 'raises on an empty line rather than returning an empty password' do
      expect { described_class.read_secret('Password: ', from_stdin: true, input: StringIO.new("\n")) }
        .to raise_error(described_class::SecretInputError, /cannot be empty/)
      expect { described_class.read_secret('Password: ', from_stdin: false, input: terminal.new(''), output: output) }
        .to raise_error(described_class::SecretInputError, /cannot be empty/)
    end

    it 'keeps a password that is only spaces' do
      expect(described_class.read_secret('Password: ', from_stdin: true, input: StringIO.new("   \n"))).to eq('   ')
    end

    it 'shows the prompt on a real terminal even when $stderr is redirected, as Lich does' do
      original_stderr = $stderr
      original_stdin = $stdin
      begin
        require 'pty'
      rescue LoadError
        skip 'needs a pseudo-terminal'
      end
      master, slave = PTY.open
      $stderr = StringIO.new
      # Lich reads $stdin, and io-console only diverts getpass's prompt to
      # $stderr when the receiver is $stdin, so the terminal has to be $stdin.
      $stdin = slave
      # Typed before the prompt appears: it must be discarded, not used.
      master.write("early\n")
      IO.select([slave], nil, nil, 2)

      reader = Thread.new { described_class.read_secret('Password: ', from_stdin: false, output: slave) }
      shown = +''
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
      until shown.include?('Password: ') || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        shown << master.read_nonblock(4096) if master.wait_readable(0.1)
      end
      expect(shown).to include('Password: ')
      master.write("pw\n")

      expect(reader.join(5)&.value).to eq('pw')
      # io-console writes its closing newline to $stderr; the prompt must not go there.
      expect($stderr.string).not_to include('Password: ')
    ensure
      reader&.kill
      $stderr = original_stderr
      $stdin = original_stdin
      [master, slave].each { |io| io.close if io && !io.closed? }
    end

    it 'never shows a reply sent the moment the prompt appears, even when the read starts late' do
      original_stdin = $stdin
      begin
        require 'pty'
      rescue LoadError
        skip 'needs a pseudo-terminal'
      end
      require 'delegate'
      master, slave = PTY.open
      $stdin = slave
      # Pauses once the prompt is on screen (a pseudo-terminal is unbuffered),
      # as a busy process might, so the reply arrives before getpass starts
      # reading. Echo has to be off by then.
      late_reader = Class.new(SimpleDelegator) do
        def print(*)
          super.tap { sleep 0.3 }
        end
      end.new(slave)

      reader = Thread.new { described_class.read_secret('Password: ', from_stdin: false, output: late_reader) }
      shown = +''
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
      until shown.include?('Password: ') || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        shown << master.read_nonblock(4096) if master.wait_readable(0.05)
      end
      expect(shown).to include('Password: ')
      master.write("sent-at-prompt\n")

      expect(reader.join(5)&.value).to eq('sent-at-prompt')
      shown << master.read_nonblock(4096) while master.wait_readable(0.2)
      expect(shown).not_to include('sent-at-prompt')
    ensure
      reader&.kill
      $stdin = original_stdin
      [master, slave].each { |io| io.close if io && !io.closed? }
    end

    it 'keeps the password hidden after Ctrl-Z and fg at the prompt, and shows the prompt again',
       if: Signal.list.key?('CONT') do
      original_stdin = $stdin
      begin
        require 'pty'
      rescue LoadError
        skip 'needs a pseudo-terminal'
      end
      master, slave = PTY.open
      $stdin = slave
      reader = Thread.new { described_class.read_secret('Password: ', from_stdin: false, output: slave) }
      shown = +''
      read_screen = lambda do |until_text|
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
        until shown.include?(until_text) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          shown << master.read_nonblock(4096) if master.wait_readable(0.05)
        end
      end
      read_screen.call('Password: ')
      expect(shown).to include('Password: ')

      # What a job-control shell does around Ctrl-Z and fg: it puts its own
      # terminal modes back (echo on), then resumes the process with SIGCONT.
      slave.echo = true
      Process.kill('CONT', Process.pid)
      read_screen.call('Password: Password: ')
      expect(shown).to include('Password: Password: ')
      master.write("typed-after-fg\n")

      expect(reader.join(5)&.value).to eq('typed-after-fg')
      shown << master.read_nonblock(4096) while master.wait_readable(0.2)
      expect(shown).not_to include('typed-after-fg')
    ensure
      reader&.kill
      $stdin = original_stdin
      [master, slave].each { |io| io.close if io && !io.closed? }
    end

    it 'catches a Ctrl-Z and fg the moment the prompt is shown',
       if: Signal.list.key?('CONT') do
      original_stdin = $stdin
      begin
        require 'pty'
      rescue LoadError
        skip 'needs a pseudo-terminal'
      end
      require 'delegate'
      master, slave = PTY.open
      $stdin = slave
      # Stops and resumes from the reader thread right after the first prompt
      # is written, as a shell's Ctrl-Z and fg would. A SIGCONT sent before
      # the handler is installed is lost, so this depends on the order of the
      # prompt and the handler, not on timing.
      stop_at_prompt = Class.new(SimpleDelegator) do
        def print(*)
          super.tap do
            next if @stopped

            @stopped = true
            __getobj__.echo = true
            Process.kill('CONT', Process.pid)
          end
        end
      end.new(slave)

      reader = Thread.new { described_class.read_secret('Password: ', from_stdin: false, output: stop_at_prompt) }
      shown = +''
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
      until shown.include?('Password: Password: ') || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        shown << master.read_nonblock(4096) if master.wait_readable(0.05)
      end
      expect(shown).to include('Password: Password: ')
      master.write("typed-after-fg\n")

      expect(reader.join(5)&.value).to eq('typed-after-fg')
      shown << master.read_nonblock(4096) while master.wait_readable(0.2)
      expect(shown).not_to include('typed-after-fg')
    ensure
      reader&.kill
      $stdin = original_stdin
      [master, slave].each { |io| io.close if io && !io.closed? }
    end

    it 'reads a real pipe' do
      reader, writer = IO.pipe
      writer.write("piped pw\n")
      writer.close

      expect(described_class.read_secret('Password: ', from_stdin: true, input: reader)).to eq('piped pw')
    ensure
      reader&.close
    end
  end

  describe '.read_master_password_line' do
    let(:output) { StringIO.new }
    # iflush discards type-ahead; getpass takes no prompt, because the reader
    # prints its own, and records what +shown+ held when the hidden read began.
    let(:hidden_terminal) do
      Class.new do
        attr_reader :shown_at_read

        def initialize(line, shown = nil)
          @line = line
          @shown = shown
          @shown_at_read = []
        end

        include HiddenTerminalGuard

        def tty? = true
        def iflush = nil

        def getpass
          require_hidden!
          @shown_at_read << @shown&.string.to_s.dup
          @line
        end

        def gets = raise('a terminal password must be read with getpass, not gets')
      end
    end

    it 'reads a terminal with echo off, printing its own prompt and no warning' do
      tty = hidden_terminal.new(' typed ', output)
      line = described_class.read_master_password_line('Enter master password: ', input: tty, output: output)

      expect(line).to eq(' typed ')
      expect(tty.shown_at_read).to eq(['Enter master password: '])
      expect(output.string).to eq("Enter master password: \n")
    end

    it 'returns nil at end-of-input on a terminal' do
      expect(described_class.read_master_password_line('Enter master password: ', input: hidden_terminal.new(nil), output: output)).to be_nil
    end

    it 'reads nothing from a pipe, shows no prompt, and points at --password-stdin' do
      pipe = StringIO.new(" hunter-two \r\nnext\n")

      expect(described_class.read_master_password_line('Enter master password: ', input: pipe, output: output)).to be_nil
      expect(pipe.pos).to eq(0)
      expect(output.string).to include('No terminal to prompt for the master password on')
      expect(output.string).to include('add --password-stdin')
      expect(output.string).not_to include('Enter master password: ')
    end
  end

  describe 'master-password prompts on a terminal' do
    let(:manager) { Lich::Common::GUI::MasterPasswordManager }
    # iflush discards type-ahead; getpass takes no prompt, because the reader
    # prints its own, and records what $stdout held when each hidden read began.
    let(:hidden_terminal) do
      Class.new do
        attr_reader :shown_at_read

        def initialize(*lines)
          @lines = lines
          @shown_at_read = []
        end

        include HiddenTerminalGuard

        def tty? = true
        def iflush = nil

        def getpass
          require_hidden!
          @shown_at_read << $stdout.string.dup
          @lines.shift
        end

        def gets = raise('a terminal password must be read with getpass, not gets')
      end
    end

    around do |example|
      original_stdin = $stdin
      original_stdout = $stdout
      $stdout = StringIO.new
      example.run
    ensure
      $stdin = original_stdin
      $stdout = original_stdout
    end

    it 'reads a new master password and its confirmation hidden, and returns it as typed' do
      $stdin = hidden_terminal.new('inner spaces ok', 'inner spaces ok')

      expect(described_class.prompt_and_confirm_password('Enter new master password')).to eq('inner spaces ok')
      expect($stdin.shown_at_read).to eq(['Enter new master password: ',
                                          "Enter new master password: \nConfirm enter new master password: "])
      expect($stdout.string).to eq("Enter new master password: \nConfirm enter new master password: \n")
    end

    it 'reads the single unlock prompt hidden, edge spaces intact' do
      $stdin = hidden_terminal.new(' padded ')

      expect(described_class.prompt_for_master_password).to eq(' padded ')
      expect($stdout.string).to eq("Enter master password: \n")
    end

    it 'reads the recovery prompt hidden and stores the password as typed' do
      File.write(yaml_file, YAML.dump('encryption_mode'                 => 'enhanced',
                                      'master_password_validation_test' => manager.create_validation_test(' padded secret '),
                                      'accounts'                        => { 'DOUG' => { 'password' => 'encrypted_pass' } }))
      allow(manager).to receive(:store_master_password).and_return(true)
      $stdin = hidden_terminal.new(' padded secret ')

      expect(described_class.recover_master_password).to eq(0)
      expect(manager).to have_received(:store_master_password).with(' padded secret ')
      expect($stdout.string).not_to include('padded secret')
    end

    context 'when the prompt gets no answer' do
      let(:no_terminal) { 'No terminal to prompt for the master password on' }
      let(:not_in_a_pipe) { 'not in a pipe' }

      def write_enhanced_entry
        File.write(yaml_file, YAML.dump('encryption_mode'                 => 'enhanced',
                                        'master_password_validation_test' => manager.create_validation_test('existing-secret'),
                                        'accounts'                        => { 'DOUG' => { 'password' => 'encrypted_pass' } }))
      end

      it 'gives the reason once for a refused pipe when recovering, reading nothing' do
        write_enhanced_entry
        $stdin = StringIO.new("piped-secret\n")

        expect(described_class.recover_master_password).to eq(1)
        expect($stdin.pos).to eq(0)
        expect($stdout.string.lines.grep(/^error:/)).to eq(["error: #{no_terminal}. To read it from a pipe, " \
                                                            "add --password-stdin (see: lich --help accounts).\n"])
        expect($stdout.string).not_to include(not_in_a_pipe)
      end

      it 'gives the reason once for a refused pipe when creating or unlocking a master password' do
        %i[prompt_and_confirm_password prompt_for_master_password].each do |prompt|
          $stdout = StringIO.new
          $stdin = StringIO.new("piped-secret\npiped-secret\n")

          expect(described_class.public_send(prompt)).to be_nil
          expect($stdout.string.scan('error:').length).to eq(1), prompt.to_s
          expect($stdout.string).to include(no_terminal)
          expect($stdout.string).not_to include(not_in_a_pipe)
        end
      end

      it 'says the input ended, once, when a terminal prompt gets Ctrl-D' do
        write_enhanced_entry
        $stdin = hidden_terminal.new(nil)

        expect(described_class.recover_master_password).to eq(1)
        expect($stdout.string.lines.grep(/^error:/)).to eq(["error: Unable to read password from STDIN / terminal\n"])
        expect($stdout.string).not_to include(no_terminal, not_in_a_pipe)
      end
    end
  end

  describe '.refresh_characters' do
    before do
      yaml_data = {
        'encryption_mode' => 'plaintext',
        'accounts'        => {
          'DOUG' => {
            'password'   => 'password',
            'characters' => [
              { 'char_name' => 'Oldchar', 'game_code' => 'DR', 'game_name' => 'DragonRealms', 'frontend' => 'wizard' }
            ]
          }
        }
      }
      File.write(yaml_file, YAML.dump(yaml_data))
      allow(Lich::Common::Authentication::CLIPassword).to receive(:validate_master_password_available).and_return(true)
    end

    it 'returns 2 when account not found' do
      exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('NONEXISTENT')
      expect(exit_code).to eq(2)
    end

    it 'returns 2 when yaml file does not exist' do
      File.delete(yaml_file)
      exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG')
      expect(exit_code).to eq(2)
    end

    it 'decrypts the stored plaintext password and authenticates with it' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Newchar', game_code: 'DR', game_name: 'DragonRealms' }])
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account)
        .and_return(true)

      Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard')

      expect(Lich::Common::Authentication).to have_received(:authenticate).with(
        account: 'DOUG',
        password: 'password',
        legacy: true
      )
    end

    it 'decrypts using the account entry.yaml encryption_mode' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Newchar', game_code: 'DR', game_name: 'DragonRealms' }])
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account)
        .and_return(true)
      allow(Lich::Common::Authentication::EntryStore).to receive(:decrypt_password).and_call_original

      Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard')

      expect(Lich::Common::Authentication::EntryStore).to have_received(:decrypt_password).with(
        'password', mode: :plaintext, account_name: 'DOUG'
      )
    end

    it 'returns 4 and does not authenticate when the stored password cannot be decrypted' do
      allow(Lich::Common::Authentication::EntryStore).to receive(:decrypt_password)
        .and_raise(StandardError, 'Master password not found in Keychain - cannot decrypt')
      allow(Lich::Common::Authentication).to receive(:authenticate)

      exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG')

      expect(exit_code).to eq(4)
      expect(Lich::Common::Authentication).not_to have_received(:authenticate)
    end

    it 'returns 3 when authentication fails' do
      allow(Lich::Common::Authentication).to receive(:authenticate).and_return(nil)

      exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG')
      expect(exit_code).to eq(3)
    end

    it 'returns 3 when no characters found' do
      allow(Lich::Common::Authentication).to receive(:authenticate).and_return([])

      exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG')
      expect(exit_code).to eq(3)
    end

    context 'with game_codes' do
      let(:fetched) do
        [
          { char_name: 'Newchar', game_code: 'DR', game_name: 'DragonRealms' },
          { char_name: 'Testchar', game_code: 'DRT', game_name: 'DragonRealms Prime Test' },
          { char_name: 'Fallenchar', game_code: 'DRF', game_name: 'DragonRealms Fallen' }
        ]
      end

      before do
        allow(Lich::Common::Authentication).to receive(:authenticate).and_return(fetched)
        allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account).and_return(true)
        allow(Lich::Common::GUI::AccountManager).to receive(:convert_auth_data_to_characters).and_call_original
      end

      it 'converts and saves only characters on the requested instances' do
        exit_code = nil
        expect {
          exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard', game_codes: %w[DR DRF])
        }.to output(/\(2 added, 2 found on DR, DRF\)/).to_stdout

        expect(exit_code).to eq(0)
        expect(Lich::Common::GUI::AccountManager).to have_received(:convert_auth_data_to_characters)
          .with([fetched[0], fetched[2]], 'wizard')
      end

      it 'returns 3 without saving when the account has no characters on the requested instances' do
        exit_code = nil
        expect {
          exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard', game_codes: %w[GS3])
        }.to output(/error: No characters found on GS3/).to_stdout

        expect(exit_code).to eq(3)
        expect(Lich::Common::GUI::AccountManager).not_to have_received(:add_or_update_account)
      end

      it 'logs why a refresh failed, never the password' do
        allow(Lich).to receive(:log)
        allow(Lich::Common::GUI::AccountManager).to receive(:convert_auth_data_to_characters).and_return([])

        expect { Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard', game_codes: %w[GS3]) }
          .to output.to_stdout
        expect { Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard') }
          .to output(/error: No valid characters found after conversion/).to_stdout
        allow(Lich::Common::Authentication).to receive(:authenticate).and_return([])
        expect { Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard') }
          .to output(/error: Authentication failed or no characters found/).to_stdout

        expect(Lich).to have_received(:log).with("error: CLI refresh characters failed - no characters on GS3 for 'DOUG'")
        expect(Lich).to have_received(:log).with("error: CLI refresh characters failed - conversion produced no characters for 'DOUG'")
        expect(Lich).to have_received(:log).with("error: CLI refresh characters failed - game server authentication failed for 'DOUG'")
      end

      it "logs the server's character count before failing on an empty game-code filter, as main did" do
        logged = []
        allow(Lich).to receive(:log) { |line| logged << line }

        expect { Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard', game_codes: %w[GS3]) }
          .to output.to_stdout

        success = "info: Authentication successful - found #{fetched.length} character(s)"
        failure = "error: CLI refresh characters failed - no characters on GS3 for 'DOUG'"
        expect(logged).to include(success, failure)
        expect(logged.index(success)).to be < logged.index(failure)
      end

      it 'does not log authentication success when authentication failed' do
        logged = []
        allow(Lich).to receive(:log) { |line| logged << line }
        allow(Lich::Common::Authentication).to receive(:authenticate).and_return([])

        expect { Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard') }.to output.to_stdout

        expect(logged.grep(/Authentication successful/)).to be_empty
        expect(logged).to include("error: CLI refresh characters failed - game server authentication failed for 'DOUG'")
      end

      it 'considers every instance when game_codes is nil' do
        Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard')

        expect(Lich::Common::GUI::AccountManager).to have_received(:convert_auth_data_to_characters).with(fetched, 'wizard')
      end
    end

    context 'with prune' do
      # The server listed DR and DRT. Movedchar left the account (two stored
      # records), DRT now has no characters, and GS3 was never listed.
      let(:stored) do
        [
          { 'char_name' => 'Oldchar', 'game_code' => 'DR', 'game_name' => 'DragonRealms', 'frontend' => 'wizard' },
          { 'char_name' => 'Movedchar', 'game_code' => 'DR', 'game_name' => 'DragonRealms', 'frontend' => 'wizard' },
          { 'char_name' => 'Movedchar', 'game_code' => 'DR', 'game_name' => 'DragonRealms', 'frontend' => 'stormfront', 'custom_launch' => 'x' },
          { 'char_name' => 'Testchar', 'game_code' => 'DRT', 'game_name' => 'DragonRealms Prime Test', 'frontend' => 'wizard' },
          { 'char_name' => 'Gschar', 'game_code' => 'GS3', 'game_name' => 'GemStone IV', 'frontend' => 'wizard' }
        ]
      end

      def legacy_list(enumerated, *chars)
        Lich::Common::Authentication::EAccess::LegacyCharacterList.new(enumerated).concat(chars)
      end

      def stored_keys
        YAML.safe_load_file(yaml_file)['accounts']['DOUG']['characters'].map { |char| [char['char_name'], char['game_code']] }
      end

      before do
        File.write(yaml_file, YAML.dump({ 'encryption_mode' => 'plaintext', 'accounts' => { 'DOUG' => { 'password' => 'password', 'characters' => stored } } }))
      end

      it 'removes every record of each character a listed instance no longer has, and adds new ones' do
        allow(Lich::Common::Authentication).to receive(:authenticate).and_return(
          legacy_list(%w[DR DRT],
                      { char_name: 'Oldchar', game_code: 'DR', game_name: 'DragonRealms' },
                      { char_name: 'Newchar', game_code: 'DR', game_name: 'DragonRealms' })
        )

        exit_code = nil
        expect {
          exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard', prune: true)
        }.to output(/removed: Movedchar \(DR\).*removed: Testchar \(DRT\).*\(1 added, 2 removed, 2 found\)/m).to_stdout

        expect(exit_code).to eq(0)
        expect(stored_keys).to contain_exactly(%w[Oldchar DR], %w[Gschar GS3], %w[Newchar DR])
      end

      it 'prunes only the --game-code instances' do
        allow(Lich::Common::Authentication).to receive(:authenticate).and_return(
          legacy_list(%w[DR DRT], { char_name: 'Oldchar', game_code: 'DR', game_name: 'DragonRealms' })
        )

        exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard', game_codes: %w[DR], prune: true)

        expect(exit_code).to eq(0)
        expect(stored_keys).to contain_exactly(%w[Oldchar DR], %w[Testchar DRT], %w[Gschar GS3])
      end

      it 'prunes a listed instance that has no characters left, even when nothing else was found' do
        allow(Lich::Common::Authentication).to receive(:authenticate).and_return(legacy_list(%w[DR DRT]))

        exit_code = nil
        expect {
          exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard', prune: true)
        }.to output(/\(no new characters, 3 removed, 0 found\)/).to_stdout

        expect(exit_code).to eq(0)
        expect(stored_keys).to eq([%w[Gschar GS3]])
      end

      it 'leaves entry.yaml alone without prune' do
        allow(Lich::Common::Authentication).to receive(:authenticate).and_return(
          legacy_list(%w[DR DRT], { char_name: 'Oldchar', game_code: 'DR', game_name: 'DragonRealms' })
        )

        expect {
          Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard')
        }.not_to(change { File.read(yaml_file) })
      end

      it 'returns 3 and removes nothing when the --game-code instances were not listed' do
        allow(Lich::Common::Authentication).to receive(:authenticate).and_return(
          legacy_list(%w[DR DRT], { char_name: 'Oldchar', game_code: 'DR', game_name: 'DragonRealms' })
        )

        exit_code = nil
        expect {
          exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard', game_codes: %w[GS3], prune: true)
        }.not_to(change { File.read(yaml_file) })
        expect(exit_code).to eq(3)
      end

      it 'removes nothing when the result does not say which instances were listed' do
        allow(Lich::Common::Authentication).to receive(:authenticate)
          .and_return([{ char_name: 'Oldchar', game_code: 'DR', game_name: 'DragonRealms' }])

        expect {
          Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard', prune: true)
        }.not_to(change { File.read(yaml_file) })
      end

      it 'returns 3 and removes nothing when conversion drops every character (defensive guard)' do
        allow(Lich::Common::Authentication).to receive(:authenticate).and_return(
          legacy_list(%w[DR DRT], { char_name: 'Oldchar', game_code: 'DR', game_name: 'DragonRealms' })
        )
        allow(Lich::Common::GUI::AccountManager).to receive(:convert_auth_data_to_characters).and_return([])

        exit_code = nil
        expect {
          exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard', prune: true)
        }.not_to(change { File.read(yaml_file) })
        expect(exit_code).to eq(3)
      end

      it 'removes every unlisted character in one save, so entry.yaml.bak holds them all' do
        allow(Lich::Common::Authentication).to receive(:authenticate).and_return(
          legacy_list(%w[DR DRT], { char_name: 'Oldchar', game_code: 'DR', game_name: 'DragonRealms' })
        )
        before_prune = File.read(yaml_file)

        exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard', prune: true)

        expect(exit_code).to eq(0)
        expect(stored_keys).to contain_exactly(%w[Oldchar DR], %w[Gschar GS3])
        expect(YAML.safe_load_file("#{yaml_file}.bak")).to eq(YAML.safe_load(before_prune))
      end

      it 'returns 1 and removes nothing when the save fails' do
        allow(Lich::Common::Authentication).to receive(:authenticate).and_return(
          legacy_list(%w[DR DRT], { char_name: 'Oldchar', game_code: 'DR', game_name: 'DragonRealms' })
        )
        allow(Lich::Common::Authentication::EntryStore).to receive(:write_yaml_file).and_raise(Errno::EACCES)

        exit_code = nil
        expect {
          expect {
            exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard', prune: true)
          }.to output(/error: Failed to remove Movedchar \(DR\), Testchar \(DRT\)/).to_stdout
        }.not_to(change { File.read(yaml_file) })
        expect(exit_code).to eq(1)
      end

      it 'keys removals on what the server returned, not on what conversion kept' do
        allow(Lich::Common::Authentication).to receive(:authenticate).and_return(
          legacy_list(%w[DR],
                      { char_name: 'Oldchar', game_code: 'DR', game_name: 'DragonRealms' },
                      { char_name: 'Movedchar', game_code: 'DR', game_name: 'DragonRealms' })
        )
        keep_first_only = ->(original, auth_data, frontend) { original.call(auth_data.first(1), frontend) }
        allow(Lich::Common::GUI::AccountManager).to receive(:convert_auth_data_to_characters).and_wrap_original(&keep_first_only)

        exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard', prune: true)

        expect(exit_code).to eq(0)
        expect(stored_keys).to include(%w[Movedchar DR])
      end

      # A C reply cut inside its last name keeps its pair count, so the count
      # guard passes it: "Movedchar" cut to "Moved" must not prune Movedchar.
      it 'keeps a stored character when a name listed on the same instance is a prefix of it' do
        allow(Lich::Common::Authentication).to receive(:authenticate).and_return(
          legacy_list(%w[DR DRT],
                      { char_name: 'Oldchar', game_code: 'DR', game_name: 'DragonRealms' },
                      { char_name: 'MOVED', game_code: 'DR', game_name: 'DragonRealms' },
                      { char_name: 'Test', game_code: 'DR', game_name: 'DragonRealms' })
        )

        exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard', game_codes: %w[DR DRT], prune: true)

        expect(exit_code).to eq(0)
        # Movedchar is kept on DR; DR's "Test" doesn't protect DRT's Testchar.
        expect(stored_keys).to include(%w[Movedchar DR], %w[Oldchar DR])
        expect(stored_keys).not_to include(%w[Testchar DRT])
      end

      it 'skips, with a note, an instance whose character list arrived incomplete' do
        list = Lich::Common::Authentication::EAccess::LegacyCharacterList.new(%w[DRT], %w[DR])
        list.push({ char_name: 'Oldchar', game_code: 'DR', game_name: 'DragonRealms' })
        allow(Lich::Common::Authentication).to receive(:authenticate).and_return(list)

        exit_code = nil
        expect {
          exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard', game_codes: %w[DR DRT], prune: true)
        }.to output(/removed: Testchar \(DRT\).*note: Nothing pruned on DR - its character list did not match its count/m).to_stdout

        expect(exit_code).to eq(0)
        expect(stored_keys).to contain_exactly(%w[Oldchar DR], %w[Movedchar DR], %w[Movedchar DR], %w[Gschar GS3])
      end
    end

    it 'merges fetched characters into existing account via AccountManager.add_or_update_account' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Newchar', game_code: 'DR', game_name: 'DragonRealms' }])
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account).and_return(true)

      exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard')

      expect(exit_code).to eq(0)
      expect(Lich::Common::GUI::AccountManager).to have_received(:add_or_update_account).with(
        anything, 'DOUG', 'password', anything
      )
    end

    it 'passes explicit frontend to convert_auth_data_to_characters' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Newchar', game_code: 'DR', game_name: 'DragonRealms' }])
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account).and_return(true)
      allow(Lich::Common::GUI::AccountManager).to receive(:convert_auth_data_to_characters).and_call_original

      Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'avalon')

      expect(Lich::Common::GUI::AccountManager).to have_received(:convert_auth_data_to_characters).with(anything, 'avalon')
    end

    it 'falls back to predominant frontend when none provided' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Newchar', game_code: 'DR', game_name: 'DragonRealms' }])
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account).and_return(true)
      allow(Lich::Common::GUI::AccountManager).to receive(:convert_auth_data_to_characters).and_call_original

      # DOUG's only existing character uses 'wizard', so that's the predominant frontend
      Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG')

      expect(Lich::Common::GUI::AccountManager).to have_received(:convert_auth_data_to_characters).with(anything, 'wizard')
    end

    it 'returns 1 when AccountManager.add_or_update_account fails' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Newchar', game_code: 'DR', game_name: 'DragonRealms' }])
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account).and_return(false)

      exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard')
      expect(exit_code).to eq(1)
    end

    it 'accurately reports the stormfront default when no frontend is selected' do
      yaml_data = {
        'encryption_mode' => 'plaintext',
        'accounts'        => {
          'DOUG' => { 'password' => 'password', 'characters' => [] }
        }
      }
      File.write(yaml_file, YAML.dump(yaml_data))

      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Newchar', game_code: 'DR', game_name: 'DragonRealms' }])
      allow(Lich::Common::Authentication::CLIPassword).to receive(:prompt_for_frontend).and_return(nil)
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account).and_return(true)
      allow(Lich::Common::GUI::AccountManager).to receive(:convert_auth_data_to_characters).and_call_original

      expect {
        Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG')
      }.to output(/note: No frontend selected - defaulted to stormfront, rerun with --frontend to change it/).to_stdout

      expect(Lich::Common::GUI::AccountManager).to have_received(:convert_auth_data_to_characters).with(anything, 'stormfront')
    end

    it 'returns 3 and does not save when conversion drops all characters (defensive guard)' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Newchar', game_code: 'DR', game_name: 'DragonRealms' }])
      allow(Lich::Common::GUI::AccountManager).to receive(:convert_auth_data_to_characters).and_return([])
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account)

      exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard')

      expect(exit_code).to eq(3)
      expect(Lich::Common::GUI::AccountManager).not_to have_received(:add_or_update_account)
    end

    # These exercise the real persistence path instead of stubbing
    # add_or_update_account, because the merge semantics being asserted here live in
    # the interaction between the two: add_or_update_account treats
    # char_name+game_code+frontend+custom_launch as the identity of a character, so a
    # refresh that rewrites frontend or drops custom_launch appends duplicates rather
    # than matching what is already stored.
    context 'when merging into stored characters' do
      def stored_characters
        YAML.load_file(yaml_file)['accounts']['DOUG']['characters']
      end

      def stub_server_characters(*names)
        allow(Lich::Common::Authentication).to receive(:authenticate).and_return(
          names.map { |n| { char_name: n, game_code: 'DR', game_name: 'DragonRealms' } }
        )
      end

      before do
        File.write(yaml_file, YAML.dump(
                                'encryption_mode' => 'plaintext',
                                'accounts'        => {
                                  'DOUG' => {
                                    'password'   => 'password',
                                    'characters' => [
                                      { 'char_name' => 'Alpha', 'game_code' => 'DR', 'game_name' => 'DragonRealms',
                                        'frontend' => 'genie', 'custom_launch' => 'genie.exe', 'custom_launch_dir' => '/opt/genie',
                                        'favorite' => true },
                                      { 'char_name' => 'Beta', 'game_code' => 'DR', 'game_name' => 'DragonRealms',
                                        'frontend' => 'avalon', 'custom_launch' => nil, 'custom_launch_dir' => nil }
                                    ]
                                  }
                                }
                              ))
      end

      it 'does not duplicate a stored character whose frontend differs from the selected one' do
        stub_server_characters('Alpha', 'Beta')

        Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard')

        expect(stored_characters.map { |c| c['char_name'] }).to contain_exactly('Alpha', 'Beta')
      end

      it 'does not duplicate a stored character that has a custom launch' do
        stub_server_characters('Alpha')

        Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'genie')

        alpha = stored_characters.select { |c| c['char_name'] == 'Alpha' }
        expect(alpha.length).to eq(1)
        expect(alpha.first['custom_launch']).to eq('genie.exe')
      end

      it 'leaves stored frontend, launch, and favorite metadata untouched' do
        stub_server_characters('Alpha', 'Beta')

        Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard')

        alpha = stored_characters.find { |c| c['char_name'] == 'Alpha' }
        expect(alpha).to include(
          'frontend' => 'genie', 'custom_launch' => 'genie.exe',
          'custom_launch_dir' => '/opt/genie', 'favorite' => true
        )
        expect(stored_characters.find { |c| c['char_name'] == 'Beta' }['frontend']).to eq('avalon')
      end

      it 'appends only characters the server reports that are not already stored' do
        stub_server_characters('Alpha', 'Beta', 'Gamma')

        exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard')

        expect(exit_code).to eq(0)
        expect(stored_characters.map { |c| c['char_name'] }).to contain_exactly('Alpha', 'Beta', 'Gamma')
        expect(stored_characters.find { |c| c['char_name'] == 'Gamma' }['frontend']).to eq('wizard')
      end

      it 'treats the same character name under a different game code as new' do
        allow(Lich::Common::Authentication).to receive(:authenticate).and_return(
          [{ char_name: 'Alpha', game_code: 'DRF', game_name: 'DragonRealms Fallen' }]
        )

        Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard')

        expect(stored_characters.map { |c| c.values_at('char_name', 'game_code') })
          .to contain_exactly(%w[Alpha DR], %w[Beta DR], %w[Alpha DRF])
      end

      it 'reports how many characters were added rather than how many the server returned' do
        stub_server_characters('Alpha', 'Beta', 'Gamma')

        expect {
          Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard')
        }.to output(/1 added, 3 found/).to_stdout
      end

      it 'returns 0 without rewriting entry.yaml when the server reports no new characters' do
        stub_server_characters('Alpha', 'Beta')
        before_contents = File.read(yaml_file)

        exit_code = Lich::Common::Authentication::CLIPassword.refresh_characters('DOUG', 'wizard')

        expect(exit_code).to eq(0)
        expect(File.read(yaml_file)).to eq(before_contents)
      end
    end
  end

  describe '.add_character' do
    before do
      yaml_data = {
        'encryption_mode' => 'plaintext',
        'accounts'        => {
          'DOUG' => {
            'password'   => 'password',
            'characters' => [
              { 'char_name' => 'Oldchar', 'game_code' => 'DR', 'game_name' => 'DragonRealms', 'frontend' => 'wizard' }
            ]
          }
        }
      }
      File.write(yaml_file, YAML.dump(yaml_data))
    end

    it 'calls AccountManager.add_character with the given char_name and default game_code' do
      allow(Lich::Common::GUI::AccountManager).to receive(:add_character)
        .and_return({ success: true, message: "Character 'Newchar' added successfully." })

      Lich::Common::Authentication::CLIPassword.add_character('DOUG', 'Newchar')

      expect(Lich::Common::GUI::AccountManager).to have_received(:add_character).with(
        anything, 'DOUG', hash_including(char_name: 'Newchar', game_code: 'DR')
      )
    end

    it 'uses an explicit game_code when provided' do
      allow(Lich::Common::GUI::AccountManager).to receive(:add_character)
        .and_return({ success: true, message: 'ok' })

      Lich::Common::Authentication::CLIPassword.add_character('DOUG', 'Newchar', game_code: 'GS3')

      expect(Lich::Common::GUI::AccountManager).to have_received(:add_character).with(
        anything, 'DOUG', hash_including(game_code: 'GS3')
      )
    end

    it 'uses an explicit frontend when provided' do
      allow(Lich::Common::GUI::AccountManager).to receive(:add_character)
        .and_return({ success: true, message: 'ok' })

      Lich::Common::Authentication::CLIPassword.add_character('DOUG', 'Newchar', frontend: 'avalon')

      expect(Lich::Common::GUI::AccountManager).to have_received(:add_character).with(
        anything, 'DOUG', hash_including(frontend: 'avalon')
      )
    end

    it 'falls back to the predominant frontend when none provided' do
      allow(Lich::Common::GUI::AccountManager).to receive(:add_character)
        .and_return({ success: true, message: 'ok' })

      # DOUG's only existing character uses 'wizard', so that's the predominant frontend
      Lich::Common::Authentication::CLIPassword.add_character('DOUG', 'Newchar')

      expect(Lich::Common::GUI::AccountManager).to have_received(:add_character).with(
        anything, 'DOUG', hash_including(frontend: 'wizard')
      )
    end

    it 'falls back to stormfront when no frontend is provided or determinable' do
      File.write(yaml_file, YAML.dump('encryption_mode' => 'plaintext', 'accounts' => { 'DOUG' => { 'password' => 'password' } }))
      allow(Lich::Common::GUI::AccountManager).to receive(:add_character)
        .and_return({ success: true, message: 'ok' })

      Lich::Common::Authentication::CLIPassword.add_character('DOUG', 'Newchar')

      expect(Lich::Common::GUI::AccountManager).to have_received(:add_character).with(
        anything, 'DOUG', hash_including(frontend: 'stormfront')
      )
    end

    it 'returns 0 on success' do
      allow(Lich::Common::GUI::AccountManager).to receive(:add_character)
        .and_return({ success: true, message: 'ok' })

      exit_code = Lich::Common::Authentication::CLIPassword.add_character('DOUG', 'Newchar')
      expect(exit_code).to eq(0)
    end

    it 'returns 1 and surfaces the message when AccountManager.add_character fails (e.g. duplicate)' do
      allow(Lich::Common::GUI::AccountManager).to receive(:add_character)
        .and_return({ success: false, message: "Character 'Newchar' already exists for DR (wizard) with this launch configuration. Duplicates are not allowed." })

      exit_code = Lich::Common::Authentication::CLIPassword.add_character('DOUG', 'Newchar')
      expect(exit_code).to eq(1)
    end

    it 'returns 1 and surfaces the message when the account does not exist' do
      allow(Lich::Common::GUI::AccountManager).to receive(:add_character)
        .and_return({ success: false, message: "Account 'NONEXISTENT' not found. Please add the account first." })

      exit_code = Lich::Common::Authentication::CLIPassword.add_character('NONEXISTENT', 'Newchar')
      expect(exit_code).to eq(1)
    end

    it 'returns 1 when yaml file is malformed' do
      File.write(yaml_file, "not: valid: yaml: [")

      exit_code = Lich::Common::Authentication::CLIPassword.add_character('DOUG', 'Newchar')
      expect(exit_code).to eq(1)
    end

    # Validity is not the CLI layer's alone to enforce: a direct call carrying a
    # retired code (GSX) or an unrecognized one must be rejected here too, before
    # AccountManager persists a record whose game_name is 'Unknown'.
    it 'returns 1 without persisting a character for a retired game code' do
      allow(Lich::Common::GUI::AccountManager).to receive(:add_character)

      exit_code = Lich::Common::Authentication::CLIPassword.add_character('DOUG', 'Newchar', game_code: 'GSX')

      expect(exit_code).to eq(1)
      expect(Lich::Common::GUI::AccountManager).not_to have_received(:add_character)
    end

    it 'returns 1 without persisting a character for an unrecognized game code' do
      allow(Lich::Common::GUI::AccountManager).to receive(:add_character)

      exit_code = Lich::Common::Authentication::CLIPassword.add_character('DOUG', 'Newchar', game_code: 'ZZ')

      expect(exit_code).to eq(1)
      expect(Lich::Common::GUI::AccountManager).not_to have_received(:add_character)
    end

    it 'persists every game code the login validator accepts' do
      allow(Lich::Common::GUI::AccountManager).to receive(:add_character)
        .and_return({ success: true, message: 'ok' })

      Lich::Common::Authentication::LoginHelpers::VALID_GAME_CODES.each do |game_code|
        expect(Lich::Common::Authentication::CLIPassword.add_character('DOUG', 'Newchar', game_code: game_code)).to eq(0), game_code
        expect(Lich::Common::GUI::AccountManager).to have_received(:add_character).with(
          anything, 'DOUG', hash_including(game_code: game_code, game_name: satisfy { |name| name != 'Unknown' })
        )
      end
    end
  end

  describe '.determine_predominant_frontend' do
    before do
      yaml_data = {
        'encryption_mode' => 'plaintext',
        'accounts'        => {
          'ACCOUNTA' => {
            'password'   => 'password',
            'characters' => [
              { 'char_name' => 'Achar1', 'game_code' => 'DR', 'game_name' => 'DragonRealms', 'frontend' => 'wizard' },
              { 'char_name' => 'Achar2', 'game_code' => 'DR', 'game_name' => 'DragonRealms', 'frontend' => 'wizard' },
              { 'char_name' => 'Achar3', 'game_code' => 'DR', 'game_name' => 'DragonRealms', 'frontend' => 'wizard' }
            ]
          },
          'ACCOUNTB' => {
            'password'   => 'password',
            'characters' => [
              { 'char_name' => 'Bchar1', 'game_code' => 'DR', 'game_name' => 'DragonRealms', 'frontend' => 'avalon' }
            ]
          }
        }
      }
      File.write(yaml_file, YAML.dump(yaml_data))
    end

    it 'only counts the target account characters, not other accounts sharing the yaml file' do
      result = Lich::Common::Authentication::CLIPassword.determine_predominant_frontend(yaml_file, 'ACCOUNTB')
      expect(result).to eq('avalon')
    end

    it 'still finds the predominant frontend for an account with multiple characters' do
      result = Lich::Common::Authentication::CLIPassword.determine_predominant_frontend(yaml_file, 'ACCOUNTA')
      expect(result).to eq('wizard')
    end

    it 'returns nil when the target account has no characters' do
      yaml_data = YAML.safe_load_file(yaml_file, permitted_classes: [Symbol])
      yaml_data['accounts']['ACCOUNTC'] = { 'password' => 'password' }
      File.write(yaml_file, YAML.dump(yaml_data))

      result = Lich::Common::Authentication::CLIPassword.determine_predominant_frontend(yaml_file, 'ACCOUNTC')
      expect(result).to be_nil
    end

    it 'returns nil when the target account does not exist' do
      result = Lich::Common::Authentication::CLIPassword.determine_predominant_frontend(yaml_file, 'NONEXISTENT')
      expect(result).to be_nil
    end

    it 'returns nil when the yaml file does not exist' do
      File.delete(yaml_file)
      result = Lich::Common::Authentication::CLIPassword.determine_predominant_frontend(yaml_file, 'ACCOUNTA')
      expect(result).to be_nil
    end
  end

  describe '.change_master_password' do
    before do
      yaml_data = {
        'encryption_mode'                 => 'enhanced',
        'master_password_validation_test' => {
          'validation_salt'    => 'salt',
          'validation_hash'    => 'hash',
          'validation_version' => 1
        },
        'accounts'                        => {
          'DOUG' => {
            'password' => 'encrypted_pass',
            'username' => 'DOUG'
          }
        }
      }
      File.write(yaml_file, YAML.dump(yaml_data))
      # Mock validation to pass for non-recovery tests
      allow(Lich::Common::Authentication::CLIPassword).to receive(:validate_master_password_available).and_return(true)
    end

    it 'returns 2 when yaml file does not exist' do
      File.delete(yaml_file)
      exit_code = Lich::Common::Authentication::CLIPassword.change_master_password('oldpass')
      expect(exit_code).to eq(2)
    end

    it 'returns 3 when not in enhanced mode' do
      yaml_data = YAML.load_file(yaml_file)
      yaml_data['encryption_mode'] = 'plaintext'
      File.write(yaml_file, YAML.dump(yaml_data))

      exit_code = Lich::Common::Authentication::CLIPassword.change_master_password('oldpass')
      expect(exit_code).to eq(3)
    end

    it 'validates old password against validation test' do
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
        .and_return(false)

      exit_code = Lich::Common::Authentication::CLIPassword.change_master_password('wrongpass')
      expect(exit_code).to eq(1)
    end

    it 'returns 1 when old password validation fails' do
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
        .and_return(false)

      exit_code = Lich::Common::Authentication::CLIPassword.change_master_password('wrongpass')
      expect(exit_code).to eq(1)
    end

    it 'prompts for new password' do
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
        .and_return(true)
      allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("newpass\n", "newpass\n")
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:create_validation_test)
        .and_return({})
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password)
        .and_return(true)
      allow(Lich::Common::GUI::PasswordCipher).to receive(:decrypt)
        .and_return('plaintext_pass')
      allow(Lich::Common::GUI::PasswordCipher).to receive(:encrypt)
        .and_return('encrypted_new')

      Lich::Common::Authentication::CLIPassword.change_master_password('oldpass')

      expect(Lich::Common::Authentication::CLIPassword).to have_received(:read_master_password_line).twice
    end

    it 're-encrypts all accounts with new password' do
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
        .and_return(true)
      allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("newpassword\n", "newpassword\n")
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:create_validation_test)
        .and_return({ 'validation_salt' => 'new_salt', 'validation_hash' => 'new_hash' })
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password)
        .and_return(true)
      allow(Lich::Common::GUI::PasswordCipher).to receive(:decrypt)
        .and_return('plaintext_pass')
      allow(Lich::Common::GUI::PasswordCipher).to receive(:encrypt)
        .and_return('encrypted_new')

      exit_code = Lich::Common::Authentication::CLIPassword.change_master_password('oldpass')

      # Verify success - re-encryption occurs as part of successful flow
      expect(exit_code).to eq(0)
    end

    it 'returns 1 when passwords do not match' do
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
        .and_return(true)
      allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("newpass1\n", "newpass2\n")

      exit_code = Lich::Common::Authentication::CLIPassword.change_master_password('oldpass')
      expect(exit_code).to eq(1)
    end

    it 'returns 1 when password is too short' do
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
        .and_return(true)
      allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("short\n", "short\n")

      exit_code = Lich::Common::Authentication::CLIPassword.change_master_password('oldpass')
      expect(exit_code).to eq(1)
    end

    it 'returns 1 when keychain update fails' do
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
        .and_return(true)
      allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("newpassword\n", "newpassword\n")
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:create_validation_test)
        .and_return({})
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password)
        .and_return(false)
      allow(Lich::Common::GUI::PasswordCipher).to receive(:decrypt)
        .and_return('plaintext_pass')
      allow(Lich::Common::GUI::PasswordCipher).to receive(:encrypt)
        .and_return('encrypted_new')

      exit_code = Lich::Common::Authentication::CLIPassword.change_master_password('oldpass')
      expect(exit_code).to eq(1)
    end

    it 'returns 0 on success' do
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
        .and_return(true)
      allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("newpassword\n", "newpassword\n")
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:create_validation_test)
        .and_return({ 'validation_salt' => 'new_salt', 'validation_hash' => 'new_hash' })
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password)
        .and_return(true)
      allow(Lich::Common::GUI::PasswordCipher).to receive(:decrypt)
        .and_return('plaintext_pass')
      allow(Lich::Common::GUI::PasswordCipher).to receive(:encrypt)
        .and_return('encrypted_new')

      exit_code = Lich::Common::Authentication::CLIPassword.change_master_password('oldpass')
      expect(exit_code).to eq(0)
    end

    it 'accepts new password as argument and does not prompt' do
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
        .and_return(true)
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:create_validation_test)
        .and_return({ 'validation_salt' => 'new_salt', 'validation_hash' => 'new_hash' })
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password)
        .and_return(true)
      allow(Lich::Common::GUI::PasswordCipher).to receive(:decrypt)
        .and_return('plaintext_pass')
      allow(Lich::Common::GUI::PasswordCipher).to receive(:encrypt)
        .and_return('encrypted_new')

      # Should NOT call $stdin.gets when new_password is provided
      expect($stdin).not_to receive(:gets)

      exit_code = Lich::Common::Authentication::CLIPassword.change_master_password('oldpass', 'newpassword')
      expect(exit_code).to eq(0)
    end

    it 'returns 1 when new password is too short (from argument)' do
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
        .and_return(true)

      exit_code = Lich::Common::Authentication::CLIPassword.change_master_password('oldpass', 'short')
      expect(exit_code).to eq(1)
    end
  end

  describe 'security concerns' do
    it 'does not log password values in change_account_password' do
      yaml_data = {
        'encryption_mode' => 'plaintext',
        'accounts'        => { 'DOUG' => { 'password' => 'oldpass' } }
      }
      File.write(yaml_file, YAML.dump(yaml_data))

      expect(Lich).not_to receive(:log).with(/oldpass|newpass/)

      Lich::Common::Authentication::CLIPassword.change_account_password('DOUG', 'newpass')
    end

    it 'does not log password values in add_account' do
      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return([{ char_name: 'Char1', game_code: 'GS3', game_name: 'GemStone IV' }])
      allow(Lich::Common::GUI::AccountManager).to receive(:add_or_update_account)
        .and_return(true)

      expect(Lich).not_to receive(:log).with(/password123|secretpass/)

      Lich::Common::Authentication::CLIPassword.add_account('DOUG', 'password123', 'stormfront')
    end

    it 'delegates account persistence to AccountManager' do
      auth_data = [
        { char_name: 'Char1', game_code: 'GS3', game_name: 'GemStone IV' }
      ]
      characters = [auth_data.first.merge(frontend: 'stormfront')]
      manager = Lich::Common::GUI::AccountManager

      allow(Lich::Common::Authentication).to receive(:authenticate)
        .and_return(auth_data)
      allow(manager).to receive(:convert_auth_data_to_characters)
        .with(auth_data, 'stormfront').and_return(characters)

      expect(manager).to receive(:add_or_update_account)
        .with(DATA_DIR, 'DOUG', 'password', characters)
        .and_return(true)

      expect(described_class.add_account('doug', 'password', 'stormfront'))
        .to eq(0)
    end
  end

  describe '.validate_master_password_available' do
    context 'with enhanced encryption mode' do
      before do
        yaml_data = {
          'encryption_mode'                 => 'enhanced',
          'master_password_validation_test' => { 'validation_salt' => 'salt', 'validation_hash' => 'hash' },
          'accounts'                        => { 'DOUG' => { 'password' => 'encrypted_pass' } }
        }
        File.write(yaml_file, YAML.dump(yaml_data))
      end

      it 'returns true when master password is available in keychain' do
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:retrieve_master_password)
          .and_return('master_password')

        result = Lich::Common::Authentication::CLIPassword.validate_master_password_available
        expect(result).to eq(true)
      end

      it 'returns false when master password is missing from keychain' do
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:retrieve_master_password)
          .and_return(nil)

        result = Lich::Common::Authentication::CLIPassword.validate_master_password_available
        expect(result).to eq(false)
      end

      it 'prints helpful recovery message when keychain is missing' do
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:retrieve_master_password)
          .and_return(nil)

        # Just verify puts is called with recovery-related output
        allow($stdout).to receive(:puts)
        expect($stdout).to receive(:puts).with(include('recover'))

        Lich::Common::Authentication::CLIPassword.validate_master_password_available
      end
    end

    context 'with non-enhanced encryption modes' do
      before do
        yaml_data = {
          'encryption_mode' => 'plaintext',
          'accounts'        => { 'DOUG' => { 'password' => 'plaintext_pass' } }
        }
        File.write(yaml_file, YAML.dump(yaml_data))
      end

      it 'returns true for plaintext mode (no keychain needed)' do
        result = Lich::Common::Authentication::CLIPassword.validate_master_password_available
        expect(result).to eq(true)
      end
    end

    context 'when yaml file does not exist' do
      it 'returns false' do
        File.delete(yaml_file) if File.exist?(yaml_file)

        result = Lich::Common::Authentication::CLIPassword.validate_master_password_available
        expect(result).to eq(false)
      end
    end
  end

  describe '.recover_master_password' do
    context 'when not in enhanced mode' do
      before do
        yaml_data = {
          'encryption_mode' => 'plaintext',
          'accounts'        => { 'DOUG' => { 'password' => 'oldpass' } }
        }
        File.write(yaml_file, YAML.dump(yaml_data))
      end

      it 'returns 3 when not in enhanced encryption mode' do
        exit_code = Lich::Common::Authentication::CLIPassword.recover_master_password
        expect(exit_code).to eq(3)
      end

      it 'prints error message about wrong mode' do
        expect($stdout).to receive(:puts).at_least(:once).with(/Enhanced|mode/)

        Lich::Common::Authentication::CLIPassword.recover_master_password
      end
    end

    context 'when yaml file does not exist' do
      it 'returns 2 when yaml file missing' do
        File.delete(yaml_file) if File.exist?(yaml_file)

        exit_code = Lich::Common::Authentication::CLIPassword.recover_master_password
        expect(exit_code).to eq(2)
      end
    end

    context 'in enhanced mode with no accounts' do
      before do
        yaml_data = {
          'encryption_mode'                 => 'enhanced',
          'master_password_validation_test' => { 'validation_salt' => 'salt', 'validation_hash' => 'hash' },
          'accounts'                        => {}
        }
        File.write(yaml_file, YAML.dump(yaml_data))
      end

      it 'returns 1 when no accounts exist to verify with' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("newpassword\n", "newpassword\n")

        exit_code = Lich::Common::Authentication::CLIPassword.recover_master_password
        expect(exit_code).to eq(1)
      end
    end

    context 'in enhanced mode with interactive password entry' do
      before do
        yaml_data = {
          'encryption_mode'                 => 'enhanced',
          'master_password_validation_test' => { 'validation_salt' => 'salt', 'validation_hash' => 'hash', 'validation_version' => 1 },
          'accounts'                        => {
            'DOUG' => {
              'password'   => 'encrypted_pass',
              'characters' => []
            }
          }
        }
        File.write(yaml_file, YAML.dump(yaml_data))
      end

      it 'prompts for new master password interactively' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("newpassword\n", "newpassword\n")
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:create_validation_test)
          .and_return({ 'validation_salt' => 'salt', 'validation_hash' => 'hash' })
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password)
          .and_return(true)
        allow(Lich::Common::GUI::PasswordCipher).to receive(:decrypt)
          .and_return('plaintext_pass')
        allow(Lich::Common::GUI::PasswordCipher).to receive(:encrypt)
          .and_return('encrypted_new')

        Lich::Common::Authentication::CLIPassword.recover_master_password

        expect(Lich::Common::Authentication::CLIPassword).to have_received(:read_master_password_line).once
      end

      it 'returns 1 when passwords do not match' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("pass1\n", "pass2\n")

        exit_code = Lich::Common::Authentication::CLIPassword.recover_master_password
        expect(exit_code).to eq(1)
      end

      it 'recovers a short existing master password that matches the validation test' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("short\n")
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password).and_return(true)
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password).and_return(true)

        exit_code = Lich::Common::Authentication::CLIPassword.recover_master_password

        expect(exit_code).to eq(0)
        expect(Lich::Common::GUI::MasterPasswordManager).to have_received(:store_master_password).with('short')
      end

      it 'still refuses a short password the validation test rejects' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("short\n")
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password).and_return(false)
        expect(Lich::Common::GUI::MasterPasswordManager).not_to receive(:store_master_password)

        expect(Lich::Common::Authentication::CLIPassword.recover_master_password).to eq(1)
      end

      it 'returns 1 when stdin is unavailable' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return(nil)

        exit_code = Lich::Common::Authentication::CLIPassword.recover_master_password
        expect(exit_code).to eq(1)
      end

      it 'validates password against validation test' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("master_password\n")
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
          .and_return(true)
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password)
          .and_return(true)

        Lich::Common::Authentication::CLIPassword.recover_master_password

        expect(Lich::Common::GUI::MasterPasswordManager).to have_received(:validate_master_password)
          .with('master_password', kind_of(Hash))
      end

      it 'stores master password in keychain after validation' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("master_password\n")
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
          .and_return(true)
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password)
          .and_return(true)

        Lich::Common::Authentication::CLIPassword.recover_master_password

        expect(Lich::Common::GUI::MasterPasswordManager).to have_received(:store_master_password)
          .with('master_password')
      end

      it 'returns 1 when password validation fails' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("wrong_password\n")
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
          .and_return(false)

        exit_code = Lich::Common::Authentication::CLIPassword.recover_master_password
        expect(exit_code).to eq(1)
      end

      it 'returns 1 when keychain storage fails' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("master_password\n")
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
          .and_return(true)
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password)
          .and_return(false)

        exit_code = Lich::Common::Authentication::CLIPassword.recover_master_password
        expect(exit_code).to eq(1)
      end

      it 'returns 0 on successful recovery' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("master_password\n")
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
          .and_return(true)
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password)
          .and_return(true)

        exit_code = Lich::Common::Authentication::CLIPassword.recover_master_password
        expect(exit_code).to eq(0)
      end
    end

    context 'in enhanced mode with direct password argument' do
      before do
        yaml_data = {
          'encryption_mode'                 => 'enhanced',
          'master_password_validation_test' => { 'validation_salt' => 'salt', 'validation_hash' => 'hash', 'validation_version' => 1 },
          'accounts'                        => {
            'DOUG' => {
              'password'   => 'encrypted_pass',
              'characters' => []
            }
          }
        }
        File.write(yaml_file, YAML.dump(yaml_data))
      end

      it 'accepts password as argument without prompting' do
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
          .and_return(true)
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password)
          .and_return(true)

        expect($stdin).not_to receive(:gets)

        Lich::Common::Authentication::CLIPassword.recover_master_password('directpassword')
      end

      it 'recovers a short direct password that matches the validation test' do
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password).and_return(true)
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password).and_return(true)

        exit_code = Lich::Common::Authentication::CLIPassword.recover_master_password('short')

        expect(exit_code).to eq(0)
        expect(Lich::Common::GUI::MasterPasswordManager).to have_received(:store_master_password).with('short')
      end

      it 'returns 1 for a short direct password the validation test rejects' do
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password).and_return(false)
        expect(Lich::Common::GUI::MasterPasswordManager).not_to receive(:store_master_password)

        expect(Lich::Common::Authentication::CLIPassword.recover_master_password('short')).to eq(1)
      end

      it 'returns 0 with valid direct password' do
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:validate_master_password)
          .and_return(true)
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password)
          .and_return(true)

        exit_code = Lich::Common::Authentication::CLIPassword.recover_master_password('validpassword12345')
        expect(exit_code).to eq(0)
      end
    end

    context 'security concerns for recovery' do
      before do
        yaml_data = {
          'encryption_mode'                 => 'enhanced',
          'master_password_validation_test' => { 'validation_salt' => 'salt', 'validation_hash' => 'hash' },
          'accounts'                        => { 'DOUG' => { 'password' => 'encrypted_pass' } }
        }
        File.write(yaml_file, YAML.dump(yaml_data))
      end

      it 'does not log master password values' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("newpassword\n", "newpassword\n")
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:create_validation_test)
          .and_return({})
        allow(Lich::Common::GUI::MasterPasswordManager).to receive(:store_master_password)
          .and_return(true)
        allow(Lich::Common::GUI::PasswordCipher).to receive(:decrypt)
          .and_return('plaintext_pass')
        allow(Lich::Common::GUI::PasswordCipher).to receive(:encrypt)
          .and_return('encrypted_new')

        expect(Lich).not_to receive(:log).with(/newpassword/)

        Lich::Common::Authentication::CLIPassword.recover_master_password
      end
    end
  end

  describe 'one master-password rule for every CLI path' do
    let(:manager) { Lich::Common::GUI::MasterPasswordManager }
    let(:edge_refusal) { 'error: New master password cannot begin or end with whitespace.' }

    before do
      allow(manager).to receive(:new_password_refusal).and_call_original
      allow(manager).to receive(:normalize_entry).and_call_original
      allow($stdout).to receive(:puts)
      allow($stdout).to receive(:print)
    end

    def write_enhanced(existing)
      File.write(yaml_file, YAML.dump('encryption_mode'                 => 'enhanced',
                                      'master_password_validation_test' => manager.create_validation_test(existing),
                                      'accounts'                        => { 'DOUG' => { 'password' => 'encrypted_pass' } }))
    end

    context 'when changing the master password' do
      before do
        write_enhanced('current-pass')
        allow(described_class).to receive(:validate_master_password_available).and_return(true)
      end

      it 'refuses an edge-space replacement typed at the prompt, writing nothing' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("replacement-secret \n", "replacement-secret \n")
        expect(manager).not_to receive(:create_validation_test)

        expect(described_class.change_master_password('current-pass')).to eq(1)
        expect(manager).to have_received(:normalize_entry).twice
        expect(manager).to have_received(:new_password_refusal).with('replacement-secret ')
        expect($stdout).to have_received(:puts).with(edge_refusal)
      end

      it 'refuses an edge-space replacement given as an argument' do
        expect(described_class.change_master_password('current-pass', ' replacement-secret')).to eq(1)
        expect(manager).to have_received(:new_password_refusal).with(' replacement-secret')
        expect($stdout).to have_received(:puts).with(edge_refusal)
      end
    end

    context 'when creating a master password at the confirmation prompt' do
      it 'refuses edge spaces with the shared message' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("\tnew-secret-value\n", "\tnew-secret-value\n")

        expect(described_class.prompt_and_confirm_password('Enter new master password')).to be_nil
        expect(manager).to have_received(:new_password_refusal).with("\tnew-secret-value")
        expect($stdout).to have_received(:puts).with(edge_refusal)
      end

      it 'returns an acceptable password exactly as typed' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("inner spaces ok\n", "inner spaces ok\n")

        expect(described_class.prompt_and_confirm_password).to eq('inner spaces ok')
      end
    end

    context 'when recovering an existing master password' do
      it 'recovers a padded password typed at the prompt, storing it as typed' do
        write_enhanced('  padded secret ')
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("  padded secret \n")
        allow(manager).to receive(:store_master_password).and_return(true)

        expect(described_class.recover_master_password).to eq(0)
        expect(manager).to have_received(:store_master_password).with('  padded secret ')
        expect(manager).not_to have_received(:new_password_refusal)
      end

      it 'recovers a short password through the real validation test' do
        write_enhanced('short')
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("short\n")
        allow(manager).to receive(:store_master_password).and_return(true)

        expect(described_class.recover_master_password).to eq(0)
        expect(manager).to have_received(:store_master_password).with('short')
      end
    end

    context 'when unlocking at the single master-password prompt' do
      it 'returns a short or padded password with only the line terminator removed' do
        allow(Lich::Common::Authentication::CLIPassword).to receive(:read_master_password_line).and_return("short\n", " padded \r\n")

        expect(described_class.prompt_for_master_password).to eq('short')
        expect(described_class.prompt_for_master_password).to eq(' padded ')
        expect(manager).not_to have_received(:new_password_refusal)
      end
    end
  end
end
