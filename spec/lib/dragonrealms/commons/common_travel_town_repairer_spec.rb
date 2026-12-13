# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'tmpdir'
require 'fileutils'
require 'common/setup_files'

require File.join(LIB_DIR, 'dragonrealms', 'commons', 'common-travel.rb')

DRCT = Lich::DragonRealms::DRCT unless defined?(DRCT)

# DRCT.town_repairers / DRCT.town_repairer read base-town.yaml through
# DRCT.get_data('town'). Here get_data is the real SetupFiles#get_data over a
# temporary scripts/data directory, so every example sees the data exactly as
# a script does: an OpenStruct of Symbol town keys holding String-keyed town
# hashes, with YAML anchors resolved.
RSpec.describe DRCT, '.town_repairers and .town_repairer' do
  let(:tmpdir) { Dir.mktmpdir('town-repairer') }
  let(:data_dir) { File.join(tmpdir, 'data') }
  let(:setup_files) { Lich::Common::SetupFiles.new }

  # dr-scripts data/base-town.yaml as shipped today (main 6aeea48d): only the
  # metal_repair / leather_repair keys. Excerpt, see spec/fixtures/README.md.
  let(:shipped_yaml) { File.read(File.join(__dir__, '..', '..', '..', 'fixtures', 'base-town-repairers.yaml')) }

  # The repairers: list the dr-scripts data PR adds: first entry is the
  # town's default, Dagul first in Therenborough, Kamze first in Langenfirth.
  # Not shipped yet; the real file may hold more towns and keys.
  let(:list_yaml) do
    <<~YAML
      Arthe Dale:
        currency: kronars
      Crossing:
        repairers:
          - id: 19093
            name: Catrox
      Therenborough:
        repairers:
          - &theren_metal
            id: 12218
            name: Dagul
          - &theren_leather
            id: 12209
            name: Kamze
      Langenfirth:
        repairers:
          - *theren_leather
          - *theren_metal
      Aesry:
        repairers:
          - id: 96
            name: Shh'yris
          - id: 7229
            name: Sefu
    YAML
  end

  let(:catrox) { { 'id' => 19_093, 'name' => 'Catrox' } }
  let(:dagul) { { 'id' => 12_218, 'name' => 'Dagul' } }
  let(:kamze) { { 'id' => 12_209, 'name' => 'Kamze' } }

  before do
    stub_const('SCRIPT_DIR', tmpdir)
    FileUtils.mkdir_p(data_dir)
    allow(DRCT).to receive(:get_data).with('town') { setup_files.get_data('town') }
  end

  after { FileUtils.remove_entry(tmpdir, true) }

  def ship(yaml)
    File.write(File.join(data_dir, 'base-town.yaml'), yaml)
  end

  def ship_custom(yaml)
    FileUtils.mkdir_p(File.join(data_dir, 'custom'))
    File.write(File.join(data_dir, 'custom', 'base-town.yaml'), yaml)
  end

  # For the malformed-entry cases, which YAML cannot easily express.
  def stub_towns(towns)
    allow(DRCT).to receive(:get_data).with('town').and_return(towns)
  end

  def messages
    Lich::Messaging.messages.map { |m| m[:message] }
  end

  describe '.town_repairers' do
    context 'with the repairers: list' do
      before { ship(list_yaml) }

      it 'lists the town repairers in the order the data gives, the default first' do
        expect(DRCT.town_repairers('Therenborough')).to eq([dagul, kamze])
        expect(DRCT.town_repairers('Langenfirth')).to eq([kamze, dagul])
        expect(DRCT.town_repairers('Crossing')).to eq([catrox])
      end
    end

    context 'with the shipped metal_repair / leather_repair keys' do
      before { ship(shipped_yaml) }

      it 'reads the data as get_data returns it: an OpenStruct of Symbol town keys' do
        towns = setup_files.get_data('town')
        expect(towns).to be_a(OpenStruct)
        expect(towns.to_h.keys).to include(:Langenfirth, :"Rossman's Landing")
      end

      it 'lists metal_repair, then leather_repair, so Langenfirth keeps Dagul first' do
        expect(DRCT.town_repairers('Therenborough')).to eq([dagul, kamze])
        expect(DRCT.town_repairers('Langenfirth')).to eq([dagul, kamze])
        expect(DRCT.town_repairers('Aesry')).to eq([{ 'id' => 96, 'name' => "Shh'yris" }, { 'id' => 7229, 'name' => 'Sefu' }])
      end

      it 'counts a repairer anchored under both keys once' do
        expect(DRCT.town_repairers('Crossing')).to eq([catrox])
        expect(DRCT.town_repairers("Rossman's Landing")).to eq([{ 'id' => 8737, 'name' => 'Unspiek' }])
        expect(DRCT.town_repairers("Muspar'i")).to eq([{ 'id' => 11_124, 'name' => 'Fekoeti' }])
      end
    end

    it 'lets an old data/custom copy replace the shipped list whole, so Langenfirth goes back to Dagul first' do
      ship(list_yaml)
      ship_custom(shipped_yaml)

      expect(DRCT.town_repairers('Langenfirth')).to eq([dagul, kamze])
    end

    it 'is empty for a town with no repairer, an unknown town, a nil or blank town, or no base-town.yaml' do
      ship(shipped_yaml)
      expect(DRCT.town_repairers('Arthe Dale')).to eq([])
      expect(DRCT.town_repairers('Atlantis')).to eq([])
      expect(DRCT.town_repairers(nil)).to eq([])
      expect(DRCT.town_repairers('')).to eq([])

      FileUtils.rm(File.join(data_dir, 'base-town.yaml'))
      expect(DRCT.town_repairers('Crossing')).to eq([])

      stub_towns(nil)
      expect(DRCT.town_repairers('Crossing')).to eq([])
    end

    it 'uses the town key exactly, so a lowercase or short name finds nothing' do
      ship(shipped_yaml)
      expect(DRCT.town_repairers('therenborough')).to eq([])
      expect(DRCT.town_repairers('Theren')).to eq([])
    end

    context 'with mixed or malformed entries' do
      it 'prefers the repairers list over the old keys when a town has both' do
        stub_towns('Therenborough' => { 'repairers' => [kamze], 'metal_repair' => dagul })
        expect(DRCT.town_repairers('Therenborough')).to eq([kamze])
      end

      it 'falls back to the old keys when the list is empty or is not a list' do
        stub_towns('A' => { 'repairers' => [], 'metal_repair' => dagul },
                   'B' => { 'repairers' => 'Dagul', 'leather_repair' => kamze })
        expect(DRCT.town_repairers('A')).to eq([dagul])
        expect(DRCT.town_repairers('B')).to eq([kamze])
      end

      it 'takes a repairers: written as one entry instead of a list' do
        ship("Crossing:\n  repairers:\n    id: 19093\n    name: Catrox\n")
        expect(DRCT.town_repairers('Crossing')).to eq([catrox])
      end

      it 'skips entries with no id, no name, or a name that is not text' do
        stub_towns('A' => { 'repairers' => [{ 'name' => 'Ghost' }, { 'id' => 1 }, { 'id' => 2, 'name' => %w[Dagul] }, 'Dagul', nil, dagul] })
        expect(DRCT.town_repairers('A')).to eq([dagul])
      end

      # town_repairers promises Integer room ids. YAML keeps a quoted id
      # ('19093') as a String, and a quoted and a bare copy of one repairer
      # (one under each old key) would otherwise both be listed.
      it 'reads an id written as quoted digits as the Integer, and lists a quoted and a bare copy once' do
        ship(<<~YAML)
          Crossing:
            repairers:
              - id: '19093'
                name: Catrox
          Therenborough:
            metal_repair:
              id: '12218'
              name: Dagul
            leather_repair:
              id: 12218
              name: Dagul
        YAML

        expect(DRCT.town_repairers('Crossing')).to eq([catrox])
        expect(DRCT.town_repairers('Crossing').first['id']).to be_an(Integer)
        expect(DRCT.town_repairers('Therenborough')).to eq([dagul])
        expect(DRCT.town_repairer('Crossing')).to eq(catrox)
      end

      it 'skips an id that is not a whole room number' do
        stub_towns('A' => { 'repairers' => [{ 'id' => 'Catrox', 'name' => 'Catrox' }, { 'id' => '12 218', 'name' => 'Dagul' },
                                            { 'id' => 1.5, 'name' => 'Kamze' }, { 'id' => -3, 'name' => 'Sefu' }, kamze] })
        expect(DRCT.town_repairers('A')).to eq([kamze])
      end

      it 'returns new hashes with only id and name, leaving the data untouched' do
        towns = { 'Crossing' => { 'repairers' => [{ 'id' => 19_093, 'name' => 'Catrox', 'note' => 'south of the bridge' }] } }
        stub_towns(towns)

        repairer = DRCT.town_repairers('Crossing').first
        repairer['name'] = 'changed'

        expect(repairer.keys).to eq(%w[id name])
        expect(towns['Crossing']['repairers'].first['name']).to eq('Catrox')
      end
    end
  end

  describe '.town_repairer' do
    context 'with the repairers: list' do
      before { ship(list_yaml) }

      it 'is the first listed repairer when no preference is given' do
        expect(DRCT.town_repairer('Therenborough')).to eq(dagul)
        expect(DRCT.town_repairer('Langenfirth')).to eq(kamze)
      end

      it 'treats nil, blank text and an empty list as no preference, without a message' do
        [nil, '', '   ', [], [nil, '']].each do |preferred|
          expect(DRCT.town_repairer('Therenborough', preferred: preferred)).to eq(dagul)
        end
        expect(messages).to be_empty
      end

      it 'matches a preferred name ignoring case and surrounding spaces' do
        expect(DRCT.town_repairer('Therenborough', preferred: 'kamze')).to eq(kamze)
        expect(DRCT.town_repairer('Therenborough', preferred: ' KAMZE ')).to eq(kamze)
      end

      it 'takes the first listed name that stands in this town' do
        expect(DRCT.town_repairer('Therenborough', preferred: %w[Catrox Kamze Dagul])).to eq(kamze)
        expect(DRCT.town_repairer('Crossing', preferred: %w[Kamze Catrox])).to eq(catrox)
      end

      it 'uses the default, without a message, when every name is a repairer in some other town' do
        expect(DRCT.town_repairer('Crossing', preferred: %w[Kamze Sefu])).to eq(catrox)
        expect(messages).to be_empty
      end

      it 'names a typo and uses the default' do
        expect(DRCT.town_repairer('Therenborough', preferred: 'Kamzee')).to eq(dagul)
        expect(messages).to eq(['DRCT: town_repairer Kamzee is no repairer in base-town.yaml; using Dagul in Therenborough.'])
      end

      it 'names a typo even when a later name matched' do
        expect(DRCT.town_repairer('Therenborough', preferred: %w[Kamzee Dagul])).to eq(dagul)
        expect(messages).to eq(['DRCT: town_repairer Kamzee is no repairer in base-town.yaml; using Dagul in Therenborough.'])
      end

      it 'names the repairer it picked, not the default, when a typo comes before a valid name' do
        expect(DRCT.town_repairer('Therenborough', preferred: %w[Kamzee Kamze])).to eq(kamze)
        expect(messages).to eq(['DRCT: town_repairer Kamzee is no repairer in base-town.yaml; using Kamze in Therenborough.'])
      end

      it 'names the typo on every call' do
        2.times { DRCT.town_repairer('Crossing', preferred: 'Catroxx') }
        expect(messages.size).to eq(2)
      end

      it 'names several typos in one message, once each' do
        expect(DRCT.town_repairer('Crossing', preferred: %w[Foo Bar foo])).to eq(catrox)
        expect(messages).to eq(['DRCT: town_repairer Foo and Bar are no repairers in base-town.yaml; using Catrox in Crossing.'])

        Lich::Messaging.clear_messages!
        DRCT.town_repairer('Crossing', preferred: %w[Foo Bar Baz])
        expect(messages).to eq(['DRCT: town_repairer Foo, Bar and Baz are no repairers in base-town.yaml; using Catrox in Crossing.'])
      end

      it 'refuses a per-town Hash setting with one message, without calling the town a typo' do
        expect(DRCT.town_repairer('Crossing', preferred: { 'Therenborough' => 'Kamze' })).to eq(catrox)
        expect(DRCT.town_repairer('Therenborough', preferred: ['Kamze', { 'Langenfirth' => 'Dagul' }])).to eq(dagul)
        expect(messages).to eq(['DRCT: town_repairer takes a name or a list of names; using Catrox in Crossing.',
                                'DRCT: town_repairer takes a name or a list of names; using Dagul in Therenborough.'])
      end

      it 'refuses a number the same way' do
        expect(DRCT.town_repairer('Crossing', preferred: 12_209)).to eq(catrox)
        expect(messages).to eq(['DRCT: town_repairer takes a name or a list of names; using Catrox in Crossing.'])
      end

      it 'is nil, without a message, for an unknown town, a nil town or a town with no repairer' do
        expect(DRCT.town_repairer('Atlantis', preferred: 'Kamzee')).to be_nil
        expect(DRCT.town_repairer(nil, preferred: { 'Crossing' => 'Catrox' })).to be_nil
        expect(DRCT.town_repairer('Arthe Dale', preferred: 'Kamze')).to be_nil
        expect(messages).to be_empty
      end
    end

    context 'with the shipped metal_repair / leather_repair keys' do
      before { ship(shipped_yaml) }

      it 'defaults to the metal_repair NPC, so Langenfirth stays with Dagul' do
        expect(DRCT.town_repairer('Langenfirth')).to eq(dagul)
        expect(DRCT.town_repairer('Fang Cove')).to eq('id' => 8392, 'name' => 'Osmandikar')
      end

      it 'lets the preference pick the leather_repair NPC' do
        expect(DRCT.town_repairer('Langenfirth', preferred: 'Kamze')).to eq(kamze)
        expect(DRCT.town_repairer('Aesry', preferred: 'sefu')).to eq('id' => 7229, 'name' => 'Sefu')
      end

      it 'checks names against every town in the OpenStruct data' do
        expect(DRCT.town_repairer('Crossing', preferred: 'Osmandikar')).to eq(catrox)
        expect(DRCT.town_repairer('Crossing', preferred: 'Ushei')).to eq(catrox)
        expect(messages).to be_empty

        DRCT.town_repairer('Crossing', preferred: 'Nobody')
        expect(messages).to eq(['DRCT: town_repairer Nobody is no repairer in base-town.yaml; using Catrox in Crossing.'])
      end

      it 'is nil, without a message, for Arthe Dale, which has no repairer' do
        expect(DRCT.town_repairer('Arthe Dale')).to be_nil
        expect(messages).to be_empty
      end
    end
  end
end
