# frozen_string_literal: true

require_relative '../../spec_helper'
require 'ox'
require 'common/gameobj'
require 'common/xmlparser'
require 'gemstone/xml_delta'
require 'dragonrealms/xml_delta'
require 'attributes/resources'

# GemStone's resources dialog, sent whenever a RESOURCE value changes. Dialogs
# are from GS4 XML logs (2026-12).
RSpec.describe 'Lich::Common::XMLParser resources dialog' do
  subject(:parser) { Lich::Common::XMLParser.new }

  let(:stored) { {} }
  let(:sorcerer) do
    %(<dialogData id='resources' clear='t'><label id='profPoints' value="Necrotic Energy: 1,190/50,000 (Weekly)     1,190/200,000 (Total)" name="Necrotic Energy" weekly='1190' weekly_max='50000' total='1190' total_max='200000'/><label id='suffused' value="Suffused Necrotic Energy: 0" name="Necrotic Energy" amount='0'/><label id='shadowEssence' value="Accumulated Shadow Essence: 2" amount='2' max='5'/></dialogData>)
  end
  let(:voln_wizard) do
    %(<dialogData id='resources' clear='t'><label id='profPoints' value="Essence: 50,000/50,000 (Weekly)     100,000/200,000 (Total)" name="Essence" weekly='50000' weekly_max='50000' total='100000' total_max='200000'/><label id='suffused' value="Suffused Essence: 2,833" name="Essence" amount='2833'/><label id='voln' value="Voln Favor: 666,963,942" amount='666963942'/></dialogData>)
  end

  # Every label at once: a sorcerer in Voln who knows Covert Arts.
  let(:everything) do
    %(<dialogData id='resources' clear='t'><label id='profPoints' value="Necrotic Energy: 50,000/50,000 (Weekly)     151,000/200,000 (Total)" name="Necrotic Energy" weekly='50000' weekly_max='50000' total='151000' total_max='200000'/><label id='suffused' value="Suffused Necrotic Energy: 384" name="Necrotic Energy" amount='384'/><label id='voln' value="Voln Favor: 9,681,988" amount='9681988'/><label id='covertCharges' value="Covert Arts Charges: 197/200" amount='197' max='200'/><label id='shadowEssence' value="Accumulated Shadow Essence: 5" amount='5' max='5'/></dialogData>)
  end

  before do
    infomon = Module.new
    stub_const('Lich::Gemstone::Infomon', infomon)
    allow(infomon).to receive(:set) { |key, value| stored[key] = value }
    allow(XMLData).to receive_messages(game: 'GSIV', name: 'Testchar')
    Lich::Resources.instance_variable_set(:@shadow_essence_reported, nil)
    expect(parser).not_to receive(:reset)
  end

  after { Lich::Resources.instance_variable_set(:@shadow_essence_reported, nil) }

  def feed(fragment)
    Ox.sax_parse(parser, fragment, convert_special: false, symbolize: false, skip: :skip_none)
  end

  it "stores a sorcerer's values" do
    feed(sorcerer)
    expect(stored).to eq('resources.type' => 'Necrotic Energy', 'resources.weekly' => 1190, 'resources.total' => 1190,
                         'resources.suffused' => 0, 'resources.shadow_essence' => 2)
  end

  it "stores a Voln wizard's values, and no shadow essence" do
    feed(voln_wizard)
    expect(stored).to eq('resources.type' => 'Essence', 'resources.weekly' => 50_000, 'resources.total' => 100_000,
                         'resources.suffused' => 2833, 'resources.voln_favor' => 666_963_942)
  end

  it 'stores every value the dialog can carry' do
    feed(everything)
    expect(stored).to eq('resources.type' => 'Necrotic Energy', 'resources.weekly' => 50_000, 'resources.total' => 151_000,
                         'resources.suffused' => 384, 'resources.voln_favor' => 9_681_988,
                         'resources.covert_arts_charges' => 197, 'resources.shadow_essence' => 5)
  end

  # Right after SACRIFICE MANA 5 spent the last of it (2026-12-31).
  it 'reads a sorcerer with no shadow essence label as having none' do
    feed(sorcerer)
    feed(%(<dialogData id='resources' clear='t'><label id='profPoints' value="Necrotic Energy: 5,580/50,000 (Weekly)     5,580/200,000 (Total)" name="Necrotic Energy" weekly='5580' weekly_max='50000' total='5580' total_max='200000'/><label id='suffused' value="Suffused Necrotic Energy: 0" name="Necrotic Energy" amount='0'/></dialogData>))
    expect(stored).to include('resources.weekly' => 5580, 'resources.shadow_essence' => 0)
  end

  it 'drops a dialog cut short by a reset, whose missing labels are not zeros' do
    parser.start_element('dialogData')
    parser.attr('id', 'resources')
    parser.attr('clear', 't')
    parser.attrs_done
    RSpec::Mocks.space.proxy_for(parser).reset
    parser.reset
    feed(%(<dialogData id='Buffs'></dialogData>))
    expect(stored).to be_empty
    expect(parser.instance_variable_get(:@resource_labels)).to be_nil
  end

  it 'ignores labels outside the resources dialog' do
    feed(%(<dialogData id='Buffs'><label id='voln' value='3:12 ' amount='7'/></dialogData>))
    expect(stored).to be_empty
  end

  it 'waits until the character is known' do
    allow(XMLData).to receive(:name).and_return('')
    feed(sorcerer)
    expect(stored).to be_empty
  end

  it 'does nothing before Infomon is loaded' do
    hide_const('Lich::Gemstone::Infomon')
    feed(sorcerer)
    expect(stored).to be_empty
  end

  it 'does nothing in DragonRealms' do
    allow(XMLData).to receive(:game).and_return('DR')
    feed(sorcerer)
    expect(stored).to be_empty
  end
end
