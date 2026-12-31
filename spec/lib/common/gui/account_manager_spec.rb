# frozen_string_literal: true

require_relative '../../../login_spec_helper'
require 'tmpdir'

RSpec.describe Lich::Common::GUI::AccountManager do
  # A fresh directory per example: a fixed path is shared with other spec
  # files (and other runs), whose cleanup would delete it mid-example.
  let(:data_dir) { Dir.mktmpdir("lich-account-manager-spec-") }
  let(:username) { "test_user" }
  let(:password) { "test_password" }

  after do
    FileUtils.rm_rf(data_dir)
  end

  describe ".add_or_update_account" do
    context "when account doesn't exist" do
      it "creates a new account" do
        # Test that a new account is created with correct structure
        expect(described_class.add_or_update_account(data_dir, username, password)).to be true

        # Verify YAML file structure
        yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)
        expect(File.exist?(yaml_file)).to be true

        yaml_data = YAML.load_file(yaml_file)
        expect(yaml_data['accounts']).to have_key(username.upcase)
        expect(yaml_data['accounts'][username.upcase]['password']).to eq(password)
        expect(yaml_data['accounts'][username.upcase]['characters']).to eq([])
      end
    end

    context "when account exists" do
      before do
        # Create existing account
        described_class.add_or_update_account(data_dir, username, "old_password")
      end

      it "updates the account password" do
        # Test that the account password is updated
        expect(described_class.add_or_update_account(data_dir, username, password)).to be true

        # Verify password is updated
        yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)
        yaml_data = YAML.load_file(yaml_file)
        expect(yaml_data['accounts'][username.upcase]['password']).to eq(password)
      end

      it "preserves existing characters" do
        # Add a character first
        yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)
        yaml_data = YAML.load_file(yaml_file)
        yaml_data['accounts'][username.upcase]['characters'] = [{ 'char_name' => 'TestChar', 'game_code' => 'GS', 'game_name' => 'GemStone', 'frontend' => 'stormfront' }]
        File.write(yaml_file, YAML.dump(yaml_data))

        # Update password
        expect(described_class.add_or_update_account(data_dir, username, password)).to be true

        # Verify characters are preserved
        yaml_data = YAML.load_file(yaml_file)
        expect(yaml_data['accounts'][username.upcase]['characters'].size).to eq(1)
        expect(yaml_data['accounts'][username.upcase]['characters'][0]['char_name']).to eq('TestChar')
      end
    end

    context "when file operations fail" do
      it "handles YAML load errors" do
        # Create invalid YAML file
        yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)
        File.write(yaml_file, "invalid: yaml: content: - ]")

        expect(described_class.add_or_update_account(data_dir, username, password)).to be false
        expect(File.read(yaml_file)).to eq("invalid: yaml: content: - ]")
      end

      it "handles file write errors" do
        allow(Lich::Common::Authentication::EntryStore).to receive(:write_yaml_file).and_raise(IOError, "write failed")

        # Should return false on write error
        expect(described_class.add_or_update_account(data_dir, username, password)).to be false
      end
    end
  end

  describe 'protected account publication' do
    let(:yaml_file) { Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir) }
    let(:original) { File.binread(yaml_file) }

    before do
      described_class.add_or_update_account(data_dir, username, password)
      original
    end

    it 'creates owner-only credentials and tightens an existing permissive file' do
      expect(File.stat(yaml_file).mode & 0o777).to eq(0o600) unless OS.windows?
      File.chmod(0o644, yaml_file)
      expect(described_class.change_password(data_dir, username, 'SyntheticChanged123!')).to be(true)
      expect(File.stat(yaml_file).mode & 0o777).to eq(0o600) unless OS.windows?
      expect(YAML.safe_load_file(yaml_file)['accounts'][username.upcase]['password']).to eq('SyntheticChanged123!')
    end

    it 'retains the exact previous account bytes in an owner-only backup on every save' do
      File.binwrite("#{yaml_file}.bak", 'older backup')
      File.chmod(0o644, "#{yaml_file}.bak")

      expect(described_class.change_password(data_dir, username, 'SyntheticChanged123!')).to be(true)

      expect(File.binread("#{yaml_file}.bak")).to eq(original)
      expect(File.stat("#{yaml_file}.bak").mode & 0o777).to eq(0o600) unless OS.windows?
      previous = File.binread(yaml_file)
      expect(described_class.remove_account(data_dir, username)).to be(true)
      expect(File.binread("#{yaml_file}.bak")).to eq(previous)
    end

    it 'keeps the backup when entry publication fails and logs safe OS diagnostics' do
      allow(Lich).to receive(:log)
      allow(File).to receive(:rename).and_wrap_original do |rename, source, destination|
        raise Errno::EACCES, 'SyntheticSecretMustNotAppear' if destination == yaml_file
        rename.call(source, destination)
      end

      expect(described_class.change_password(data_dir, username, 'SyntheticChanged123!')).to be(false)

      expect(File.binread(yaml_file)).to eq(original)
      expect(File.binread("#{yaml_file}.bak")).to eq(original)
      expect(File.stat("#{yaml_file}.bak").mode & 0o777).to eq(0o600) unless OS.windows?
      expect(Lich).to have_received(:log).with("error: Could not save account data to #{yaml_file.inspect}: Errno::EACCES (errno=#{Errno::EACCES::Errno})")
      expect(Lich).not_to have_received(:log).with(/SyntheticSecretMustNotAppear/)
    end

    it 'does not include serialization exception contents in diagnostics or overwrite the backup' do
      File.binwrite("#{yaml_file}.bak", 'older backup')
      allow(Lich).to receive(:log)
      allow(YAML).to receive(:dump).and_raise(TypeError, 'SyntheticSecretMustNotAppear')

      expect(described_class.change_password(data_dir, username, 'SyntheticChanged123!')).to be(false)

      expect(File.binread(yaml_file)).to eq(original)
      expect(File.binread("#{yaml_file}.bak")).to eq('older backup')
      expect(Lich).to have_received(:log).with("error: Could not save account data to #{yaml_file.inspect}: TypeError")
      expect(Lich).not_to have_received(:log).with(/SyntheticSecretMustNotAppear/)
    end

    it 'preserves original bytes and removes temporary files after a partial write' do
      allow(Tempfile).to receive(:create).and_wrap_original do |create, *args, &block|
        create.call(*args) do |file|
          allow(file).to receive(:write).and_wrap_original do |write, content|
            write.call(content.byteslice(0, 8))
            raise IOError, 'synthetic partial write'
          end
          block.call(file)
        end
      end
      expect(described_class.change_password(data_dir, username, 'SyntheticChanged123!')).to be(false)
      expect(File.binread(yaml_file)).to eq(original)
      expect(Dir.children(data_dir)).to contain_exactly('entry.yaml', 'entry.yaml.lock', 'entry.yaml.bak.lock')
    end

    it 'does not remove an account when publication fails' do
      allow(File).to receive(:rename).and_raise(IOError, 'synthetic publication failure')
      expect(described_class.remove_account(data_dir, username)).to be(false)
      expect(File.binread(yaml_file)).to eq(original)
    end

    it 'does not publish a failed password encryption result' do
      allow(Lich::Common::Authentication::EntryStore).to receive(:encrypt_password).and_return(nil)
      expect(described_class.change_password(data_dir, username, 'SyntheticChanged123!')).to be(false)
      expect(File.binread(yaml_file)).to eq(original)
    end
  end

  describe ".remove_account" do
    context "when account exists" do
      before do
        # Create existing account
        described_class.add_or_update_account(data_dir, username, "password")
      end

      it "removes the account" do
        # Test that the account is removed
        expect(described_class.remove_account(data_dir, username)).to be true

        # Verify account is removed
        yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)
        yaml_data = YAML.load_file(yaml_file)
        expect(yaml_data['accounts']).not_to have_key(username)
      end
    end

    context "when account doesn't exist" do
      before do
        # Create YAML file without the account
        yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)
        File.write(yaml_file, YAML.dump({ 'accounts' => {} }))
      end

      it "returns false" do
        # Test that false is returned when account doesn't exist
        expect(described_class.remove_account(data_dir, username)).to be false
      end
    end

    context "when file doesn't exist" do
      it "returns false" do
        # Test that false is returned when file doesn't exist
        expect(described_class.remove_account(data_dir, username)).to be false
      end
    end
  end

  describe ".change_password" do
    it "delegates to add_or_update_account with normalized username" do
      # Test that change_password delegates to add_or_update_account with UPCASE username
      expect(described_class).to receive(:add_or_update_account).with(data_dir, username.upcase, password)
      described_class.change_password(data_dir, username, password)
    end
  end

  describe ".add_character" do
    let(:character_data) do
      {
        char_name: "TestChar",
        game_code: "GS",
        game_name: "GemStone",
        frontend: "stormfront",
        custom_launch: nil,
        custom_launch_dir: nil
      }
    end

    before do
      # Create account
      described_class.add_or_update_account(data_dir, username, "password")
    end

    context "when account exists" do
      it "adds a character to the account" do
        # Test that the character is added
        result = described_class.add_character(data_dir, username, character_data)
        expect(result[:success]).to be true

        # Verify character is added
        yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)
        yaml_data = YAML.load_file(yaml_file)
        expect(yaml_data['accounts'][username.upcase]['characters'].size).to eq(1)
        expect(yaml_data['accounts'][username.upcase]['characters'][0]['char_name']).to eq(character_data[:char_name].capitalize)
        expect(yaml_data['accounts'][username.upcase]['characters'][0]['game_code']).to eq(character_data[:game_code])
      end

      it "adds multiple characters to the account" do
        # Add first character
        described_class.add_character(data_dir, username, character_data)

        # Add second character
        second_character = character_data.merge(char_name: "SecondChar")
        result = described_class.add_character(data_dir, username, second_character)
        expect(result[:success]).to be true

        # Verify both characters are present
        yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)
        yaml_data = YAML.load_file(yaml_file)
        expect(yaml_data['accounts'][username.upcase]['characters'].size).to eq(2)
        expect(yaml_data['accounts'][username.upcase]['characters'][1]['char_name']).to eq("Secondchar")
      end
    end

    context "when account doesn't exist" do
      it "returns false" do
        # Test that false is returned when account doesn't exist
        result = described_class.add_character(data_dir, "nonexistent", character_data)
        expect(result[:success]).to be false
      end
    end
  end

  describe ".remove_character" do
    let(:char_name) { "TestChar" }
    let(:game_code) { "GS" }

    before do
      # Create account with character
      described_class.add_or_update_account(data_dir, username, "password")
      yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)
      yaml_data = YAML.load_file(yaml_file)
      yaml_data['accounts'][username.upcase]['characters'] = [
        {
          'char_name' => char_name.capitalize,
          'game_code' => game_code,
          'game_name' => 'GemStone',
          'frontend'  => 'stormfront'
        }
      ]
      File.write(yaml_file, YAML.dump(yaml_data))
    end

    context "when character exists" do
      it "removes the character" do
        # Test that the character is removed
        expect(described_class.remove_character(data_dir, username, char_name, game_code)).to be true

        # Verify character is removed
        yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)
        yaml_data = YAML.load_file(yaml_file)
        expect(yaml_data['accounts'][username.upcase]['characters'].size).to eq(0)
      end

      it "removes only the entry with the matching custom launch command" do
        yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)
        yaml_data = YAML.load_file(yaml_file)
        yaml_data['accounts'][username.upcase]['characters'] = [
          {
            'char_name'     => char_name.capitalize,
            'game_code'     => game_code,
            'game_name'     => 'GemStone',
            'frontend'      => 'stormfront',
            'custom_launch' => nil
          },
          {
            'char_name'     => char_name.capitalize,
            'game_code'     => game_code,
            'game_name'     => 'GemStone',
            'frontend'      => 'stormfront',
            'custom_launch' => '/opt/warlock'
          }
        ]
        File.write(yaml_file, YAML.dump(yaml_data))

        expect(
          described_class.remove_character(
            data_dir, username, char_name, game_code, 'stormfront', '/opt/warlock'
          )
        ).to be true

        remaining = YAML.load_file(yaml_file)['accounts'][username.upcase]['characters']
        expect(remaining.map { |character| character['custom_launch'] }).to eq([nil])
      end
    end

    context "when character doesn't exist" do
      it "returns false" do
        # Test that false is returned when character doesn't exist
        expect(described_class.remove_character(data_dir, username, "NonexistentChar", game_code)).to be false
      end
    end

    context "when account doesn't exist" do
      it "returns false" do
        # Test that false is returned when account doesn't exist
        expect(described_class.remove_character(data_dir, "nonexistent", char_name, game_code)).to be false
      end
    end
  end

  describe ".remove_characters" do
    let(:yaml_file) { Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir) }

    def stored_names
      YAML.load_file(yaml_file)['accounts'][username.upcase]['characters'].map { |char| [char['char_name'], char['game_code'], char['frontend']] }
    end

    before do
      described_class.add_or_update_account(data_dir, username, "password")
      yaml_data = YAML.load_file(yaml_file)
      yaml_data['accounts'][username.upcase]['characters'] = [
        { 'char_name' => 'Alpha', 'game_code' => 'DR', 'frontend' => 'stormfront' },
        { 'char_name' => 'Alpha', 'game_code' => 'DR', 'frontend' => 'wizard', 'custom_launch' => '/opt/x' },
        { 'char_name' => 'Beta', 'game_code' => 'DR', 'frontend' => 'stormfront' },
        { 'char_name' => 'Alpha', 'game_code' => 'DRT', 'frontend' => 'stormfront' },
        { 'char_name' => 'Gamma', 'game_code' => 'GS3', 'frontend' => 'stormfront' }
      ]
      File.write(yaml_file, YAML.dump(yaml_data))
    end

    it "removes every record of each pair in one save, so the backup holds the file from before" do
      before_removal = File.read(yaml_file)

      removed = described_class.remove_characters(data_dir, username, [%w[ALPHA DR], %w[Beta DR]])

      expect(removed).to eq([%w[ALPHA DR], %w[Beta DR]])
      expect(stored_names).to eq([%w[Alpha DRT stormfront], %w[Gamma GS3 stormfront]])
      expect(File.read("#{yaml_file}.bak")).to eq(before_removal)
    end

    it "returns only the pairs that matched, and writes nothing when none did" do
      expect(described_class.remove_characters(data_dir, username, [%w[Beta DR], %w[Nobody DR]])).to eq([%w[Beta DR]])
      expect { expect(described_class.remove_characters(data_dir, username, [%w[Nobody DR]])).to eq([]) }
        .not_to(change { File.read(yaml_file) })
    end

    it "returns false and removes nothing when the save fails" do
      allow(Lich::Common::Authentication::EntryStore).to receive(:write_yaml_file).and_raise(Errno::EACCES)

      expect { expect(described_class.remove_characters(data_dir, username, [%w[Beta DR]])).to be(false) }
        .not_to(change { File.read(yaml_file) })
    end

    it "returns false when the account doesn't exist" do
      expect(described_class.remove_characters(data_dir, "nonexistent", [%w[Beta DR]])).to be(false)
    end
  end

  describe ".get_all_accounts" do
    context "when accounts exist" do
      before do
        # Create accounts with characters
        described_class.add_or_update_account(data_dir, "user1", "pass1")
        described_class.add_character(data_dir, "user1", {
          char_name: "Char1",
          game_code: "GS",
          game_name: "GemStone",
          frontend: "stormfront"
        })

        described_class.add_or_update_account(data_dir, "user2", "pass2")
        described_class.add_character(data_dir, "user2", {
          char_name: "Char2",
          game_code: "DR",
          game_name: "DragonRealms",
          frontend: "wizard"
        })
      end

      it "returns all accounts with their characters" do
        # Test that all accounts and characters are returned
        accounts = described_class.get_all_accounts(data_dir)

        expect(accounts.keys).to contain_exactly("USER1", "USER2")
        expect(accounts["USER1"].size).to eq(1)
        expect(accounts["USER1"][0][:char_name]).to eq("Char1")
        expect(accounts["USER2"].size).to eq(1)
        expect(accounts["USER2"][0][:char_name]).to eq("Char2")
      end
    end

    context "when no accounts exist" do
      before do
        # Create empty YAML file
        yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)
        File.write(yaml_file, YAML.dump({ 'accounts' => {} }))
      end

      it "returns empty hash" do
        # Test that empty hash is returned when no accounts exist
        expect(described_class.get_all_accounts(data_dir)).to eq({})
      end
    end

    context "when file doesn't exist" do
      it "returns empty hash" do
        # Test that empty hash is returned when file doesn't exist
        expect(described_class.get_all_accounts(data_dir)).to eq({})
      end
    end
  end

  describe ".get_accounts" do
    context "when accounts exist" do
      before do
        # Create accounts
        described_class.add_or_update_account(data_dir, "user1", "pass1")
        described_class.add_or_update_account(data_dir, "user2", "pass2")
      end

      it "returns array of account usernames" do
        # Test that array of account usernames is returned
        accounts = described_class.get_accounts(data_dir)

        expect(accounts).to contain_exactly("USER1", "USER2")
      end
    end

    context "when no accounts exist" do
      before do
        # Create empty YAML file
        yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)
        File.write(yaml_file, YAML.dump({ 'accounts' => {} }))
      end

      it "returns empty array" do
        # Test that empty array is returned when no accounts exist
        expect(described_class.get_accounts(data_dir)).to eq([])
      end
    end

    context "when file doesn't exist" do
      it "returns empty array" do
        # Test that empty array is returned when file doesn't exist
        expect(described_class.get_accounts(data_dir)).to eq([])
      end
    end
  end

  describe ".get_characters" do
    context "when account with characters exists" do
      before do
        # Create account with characters
        described_class.add_or_update_account(data_dir, username, "password")
        result1 = described_class.add_character(data_dir, username, {
          char_name: "Char1",
          game_code: "GS",
          game_name: "GemStone",
          frontend: "stormfront"
        })
        result2 = described_class.add_character(data_dir, username, {
          char_name: "Char2",
          game_code: "DR",
          game_name: "DragonRealms",
          frontend: "wizard"
        })
        # Ensure both characters were added successfully
        expect(result1[:success]).to be true
        expect(result2[:success]).to be true
      end

      it "returns array of character data hashes" do
        # Test that array of character data hashes is returned
        characters = described_class.get_characters(data_dir, username)

        expect(characters.size).to eq(2)
        expect(characters[0][:char_name]).to eq("Char1")
        expect(characters[1][:char_name]).to eq("Char2")
      end
    end

    context "when account exists but has no characters" do
      before do
        # Create account without characters
        described_class.add_or_update_account(data_dir, username, "password")
      end

      it "returns empty array" do
        # Test that empty array is returned when account has no characters
        expect(described_class.get_characters(data_dir, username)).to eq([])
      end
    end

    context "when account doesn't exist" do
      before do
        # Create YAML file without the account
        yaml_file = Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir)
        File.write(yaml_file, YAML.dump({ 'accounts' => {} }))
      end

      it "returns empty array" do
        # Test that empty array is returned when account doesn't exist
        expect(described_class.get_characters(data_dir, username)).to eq([])
      end
    end

    context "when file doesn't exist" do
      it "returns empty array" do
        # Test that empty array is returned when file doesn't exist
        expect(described_class.get_characters(data_dir, username)).to eq([])
      end
    end
  end

  # Issue #1521: every write and lookup must agree on one normalized char_name,
  # and lookups must also normalize the stored side, since entry.yaml can hold
  # names written by older code in a different form.
  describe "character name normalization" do
    let(:yaml_file) { Lich::Common::Authentication::EntryStore.yaml_file_path(data_dir) }
    let(:character) { { char_name: 'Alpha Beta', game_code: 'DR', game_name: 'DragonRealms', frontend: 'wizard' } }

    def stored_names
      YAML.load_file(yaml_file)['accounts'][username.upcase]['characters'].map { |char| char['char_name'] }
    end

    def store_raw(*names)
      yaml_data = YAML.load_file(yaml_file)
      yaml_data['accounts'][username.upcase]['characters'] = names.map do |name|
        { 'char_name' => name, 'game_code' => 'DR', 'game_name' => 'DragonRealms', 'frontend' => 'wizard' }
      end
      File.write(yaml_file, YAML.dump(yaml_data))
    end

    it "does not duplicate a multi-word character re-added through add_or_update_account" do
      described_class.add_or_update_account(data_dir, username, password, [character])
      described_class.add_or_update_account(data_dir, username, password, [character])

      expect(stored_names).to eq(['Alpha Beta'])
    end

    it "writes the same form from add_character as from a new account" do
      described_class.add_or_update_account(data_dir, username, password)

      result = described_class.add_character(data_dir, username, character.merge(char_name: 'alpha beta'))

      expect(result[:success]).to be true
      expect(stored_names).to eq(['Alpha Beta'])
    end

    it "removes the multi-word character add_or_update_account wrote" do
      described_class.add_or_update_account(data_dir, username, password, [character])

      expect(described_class.remove_character(data_dir, username, 'Alpha Beta', 'DR', 'wizard')).to be true
      expect(stored_names).to eq([])
    end

    it "removes a record stored in the old String#capitalize form" do
      described_class.add_or_update_account(data_dir, username, password)
      store_raw('Alpha beta')

      expect(described_class.remove_character(data_dir, username, 'Alpha beta', 'DR', 'wizard')).to be true
      expect(stored_names).to eq([])
    end

    it "removes a hand-edited record whose casing no write path produces" do
      described_class.add_or_update_account(data_dir, username, password)
      store_raw('TestChar')

      expect(described_class.remove_character(data_dir, username, 'TestChar', 'DR', 'wizard')).to be true
      expect(stored_names).to eq([])
    end

    it "treats an old-form record as the same character when merging" do
      described_class.add_or_update_account(data_dir, username, password)
      store_raw('Alpha beta')

      described_class.add_or_update_account(data_dir, username, password, [character])

      expect(stored_names).to eq(['Alpha beta'])
    end

    it "rejects an old-form record as a duplicate in add_character" do
      described_class.add_or_update_account(data_dir, username, password)
      store_raw('Alpha beta')

      result = described_class.add_character(data_dir, username, character)

      expect(result[:success]).to be false
      expect(stored_names).to eq(['Alpha beta'])
    end

    it "strips padding so a typed trailing space does not create a second record" do
      described_class.add_or_update_account(data_dir, username, password, [character.merge(char_name: 'Mahtra')])

      expect(described_class.add_character(data_dir, username, character.merge(char_name: 'Mahtra '))[:success]).to be false
      described_class.add_or_update_account(data_dir, username, password, [character.merge(char_name: ' mahtra')])

      expect(stored_names).to eq(['Mahtra'])
    end

    it "rejects a blank name in add_character" do
      described_class.add_or_update_account(data_dir, username, password)

      result = described_class.add_character(data_dir, username, character.merge(char_name: '   '))

      expect(result).to eq(success: false, message: "Character name cannot be empty.")
      expect(stored_names).to eq([])
    end
  end
end
