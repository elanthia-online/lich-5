# frozen_string_literal: true

require 'rspec'
require 'tmpdir'
require 'yaml'
require 'fileutils'

require_relative '../../../support/data_dir'
require_relative '../../../login_spec_helper'
require_relative '../../../../lib/common/authentication/account_characters'
require_relative '../../../../lib/common/authentication/eaccess'

RSpec.describe Lich::Common::Authentication::AccountCharacters do
  let(:data_dir) { Dir.mktmpdir }
  let(:yaml_file) { File.join(data_dir, 'entry.yaml') }
  let(:legacy_list) { Lich::Common::Authentication::EAccess::LegacyCharacterList }

  after { FileUtils.rm_rf(data_dir) }

  def write_accounts(accounts)
    File.write(yaml_file, { 'encryption_mode' => 'plaintext', 'accounts' => accounts }.to_yaml)
  end

  def server(*chars)
    chars.map { |name, code| { char_name: name, game_code: code, game_name: "Game #{code}" } }
  end

  def stored(*chars)
    chars.map { |name, code, frontend| { 'char_name' => name, 'game_code' => code, 'frontend' => frontend || 'wizard' } }
  end

  describe '.most_common' do
    it 'picks the value most entries share and ignores nil and empty values' do
      expect(described_class.most_common(['genie', nil, '', 'wizard', 'wizard', 'genie', 'wizard'])).to eq('wizard')
    end

    it 'gives a tie to the value seen first' do
      expect(described_class.most_common(%w[genie wizard wizard genie])).to eq('genie')
    end

    it 'returns nil when nothing counts' do
      expect(described_class.most_common([nil, ''])).to be_nil
    end
  end

  describe 'account defaults' do
    before do
      write_accounts(
        'DRONLY' => { 'password' => 'x', 'characters' => stored(['A', 'DR', 'genie'], ['B', 'DR', 'genie'], ['C', 'GS3', 'wizard']) },
        'OTHER'  => { 'password' => 'x', 'characters' => stored(%w[D GS3 wizard], %w[E GS3 wizard], %w[F GS3 wizard]) },
        'EMPTY'  => { 'password' => 'x', 'characters' => [] }
      )
    end

    it "takes the frontend and game from that account's characters only" do
      expect(described_class.predominant_frontend(yaml_file, 'DRONLY')).to eq('genie')
      expect(described_class.predominant_game_code(yaml_file, 'DRONLY')).to eq('DR')
    end

    it 'falls back to stormfront for an account with no characters' do
      expect(described_class.predominant_frontend(yaml_file, 'EMPTY')).to be_nil
      expect(described_class.default_frontend(data_dir, 'EMPTY')).to eq('stormfront')
      expect(described_class.default_frontend(data_dir, 'DRONLY')).to eq('genie')
    end

    it 'returns nil for an unknown account or a missing entry.yaml' do
      expect(described_class.predominant_game_code(yaml_file, 'NOBODY')).to be_nil
      expect(described_class.predominant_frontend(File.join(data_dir, 'missing.yaml'), 'DRONLY')).to be_nil
    end
  end

  describe '.select' do
    it 'refuses a failed or empty authentication' do
      [nil, [], { 'key' => 'abc' }].each do |auth|
        expect { described_class.select(auth) }
          .to raise_error(described_class::Error, 'Authentication failed or no characters found') { |e| expect(e.reason).to eq(:auth_failed) }
      end
    end

    it 'keeps only characters on the requested instances' do
      selection = described_class.select(server(%w[Ann DR], %w[Bob GS3], %w[Cy DRF]), game_codes: %w[DR DRF])

      expect(selection.characters.map { |c| c[:char_name] }).to eq(%w[Ann Cy])
      expect(selection.prune_codes).to eq([])
    end

    it 'refuses when the filter leaves nothing to add or prune' do
      expect { described_class.select(server(%w[Bob GS3]), game_codes: ['DR']) }
        .to raise_error(described_class::Error, 'No characters found on DR') { |e| expect(e.reason).to eq(:no_characters_on_instances) }
    end

    it 'lets a prune go ahead on an enumerated instance that now has no characters' do
      auth = legacy_list.new(%w[DR GS3], [])
      auth.concat(server(%w[Bob GS3]))

      selection = described_class.select(auth, game_codes: ['DR'], prune: true)

      expect(selection.characters).to eq([])
      expect(selection.prune_codes).to eq(['DR'])
    end

    it 'reports instances whose list came back incomplete, and does not prune them' do
      auth = legacy_list.new(%w[DR], %w[GS3])
      auth.concat(server(%w[Ann DR]))

      selection = described_class.select(auth, prune: true)

      expect(selection.prune_codes).to eq(['DR'])
      expect(selection.skipped_codes).to eq(['GS3'])
    end

    it 'prunes nothing without prune: or without an enumerated list' do
      auth = legacy_list.new(%w[DR], [])
      auth.concat(server(%w[Ann DR]))

      expect(described_class.select(auth).prune_codes).to eq([])
      expect(described_class.select(server(%w[Ann DR]), prune: true).prune_codes).to eq([])
    end
  end

  describe '.changes' do
    let(:stored_chars) { stored(%w[Ann DR genie], %w[ann DR wizard], %w[Gone DR genie], %w[Kept GS3 genie]) }

    it 'adds only characters not stored under any frontend, with the chosen frontend' do
      selection = described_class.select(server(%w[Ann DR], %w[New DR]))

      changes = described_class.changes(selection, stored_chars, 'avalon')

      expect(changes.new_characters).to eq([{ char_name: 'New', game_code: 'DR', game_name: 'Game DR', frontend: 'avalon' }])
      expect(changes.unlisted).to eq([])
      expect(changes.found).to eq(2)
    end

    it 'stores new characters with stormfront when no frontend was chosen' do
      changes = described_class.changes(described_class.select(server(%w[New DR])), [], nil)

      expect(changes.new_characters.first[:frontend]).to eq('stormfront')
    end

    it 'prunes unlisted characters on prunable instances only, once per character' do
      auth = legacy_list.new(%w[DR], [])
      auth.concat(server(%w[Ann DR]))

      changes = described_class.changes(described_class.select(auth, prune: true), stored_chars, 'genie')

      expect(changes.unlisted).to eq([%w[Gone DR]])
    end

    it 'keeps a stored name whose listed name is a cut-off prefix of it' do
      auth = legacy_list.new(%w[DR], [])
      auth.concat(server(%w[Ida DR]))

      changes = described_class.changes(described_class.select(auth, prune: true), stored(%w[Idavoll DR]), 'genie')

      expect(changes.unlisted).to eq([])
    end

    it 'refuses when the server listed characters but none converted' do
      selection = described_class::Selection.new(characters: [{ char_name: 'NoGame' }], prune_codes: ['DR'],
                                                 skipped_codes: [], game_codes: nil)

      expect { described_class.changes(selection, stored_chars, 'genie') }
        .to raise_error(described_class::Error, 'No valid characters found after conversion') { |e| expect(e.reason).to eq(:conversion_empty) }
    end
  end
end
