# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'ox'
require 'common/gameobj'
require 'common/inventory'
require 'dragonrealms/commons/common'
require 'dragonrealms/commons/common-items'

DRCI = Lich::DragonRealms::DRCI unless defined?(DRCI)

# DRCI.stacks_named, feed_full_name, reachable_feed_item? and count_stack read
# a real Inventory snapshot, parsed from inventory feed XML by
# Inventory.observe. The herb names and ids are from a 2026-12-18 DR log
# (Nelis): the shop's dried red flowers #79829034 in a duffel bag #77343474,
# which `get my dried flower` could not reach ("What were you referring to?").
RSpec.describe Lich::DragonRealms::DRCI do
  let(:inventory) { Lich::Common::Inventory }

  before do
    allow(Lich).to receive(:log)
    g = Lich::Common::GameObj
    %i[@@inv @@loot @@contents @@room_desc @@npcs @@pcs @@index @@type_cache].each do |cv|
      g.class_variable_get(cv).clear if g.class_variable_defined?(cv)
    end
    inventory.reset!
    described_class.clear_thrown_away
  end

  # One feed item.
  #
  # @param id [String]
  # @param loc [String] "relation,parent"
  # @param name [String] the feed's "article,adjective,noun" name
  # @param extra [String] other attributes
  # @return [String]
  def feed_item(id, loc, name, extra = '')
    "<i id='#{id}' loc='#{loc}' name=\"#{name}\" weight='1' #{extra}/>"
  end

  # Parses a feed response holding these items and returns the snapshot.
  #
  # @param items [Array<String>] {#feed_item} strings
  # @return [Lich::Common::Inventory::Snapshot]
  def snapshot_of(*items)
    inventory.observe("<inventoryManager id='unsolicited' room='1'>#{items.join}</inventoryManager>")
    inventory.instance_variable_get(:@snapshot)
  end

  let(:duffel) { feed_item('77343474', 'worn,player', 'a,heavy silk duffel,bag', "in_max='200'") }
  let(:shop_flowers) { feed_item('79829034', 'in,77343474', 'some,dried red,flowers', "long='some dried red flowers'") }
  let(:fresh_flowers) { feed_item('79829040', 'in,77343474', 'some,red,flowers', "long='some red flowers'") }

  describe '.feed_full_name' do
    it 'reads the long name without its article, lowercased' do
      item = snapshot_of(duffel, shop_flowers)['79829034']
      expect(described_class.feed_full_name(item)).to eq('dried red flowers')
    end

    it 'falls back to the short name when the feed gives no long name' do
      item = snapshot_of(duffel, feed_item('5', 'in,77343474', 'some,dried,dioica'))['5']
      expect(described_class.feed_full_name(item)).to eq('dried dioica')
    end
  end

  describe '.stacks_named' do
    it 'finds the shop dried red flowers by their full name, not the fresh ones' do
      snapshot = snapshot_of(duffel, shop_flowers, fresh_flowers)
      expect(described_class.stacks_named('dried red flowers', snapshot: snapshot).map(&:id)).to eq(['79829034'])
    end

    it 'ignores a leading article and the case of the name asked for' do
      snapshot = snapshot_of(duffel, shop_flowers)
      expect(described_class.stacks_named('Some Dried Red Flowers', snapshot: snapshot).map(&:id)).to eq(['79829034'])
    end

    it 'leaves out a stack in a closed container' do
      closed = feed_item('6', 'worn,player', 'a,leather,pouch', "in_max='10' flags='closed'")
      snapshot = snapshot_of(closed, feed_item('7', 'in,6', 'some,dried red,flowers', "long='some dried red flowers'"))
      expect(described_class.stacks_named('dried red flowers', snapshot: snapshot)).to eq([])
    end

    it 'leaves out a stack in a container reached another way (an eddy)' do
      eddy = feed_item('8', 'worn,player', 'an,effervescent,eddy', "in_max='100' in_selector='portal'")
      snapshot = snapshot_of(eddy, feed_item('9', 'in,8', 'some,dried red,flowers', "long='some dried red flowers'"))
      expect(described_class.stacks_named('dried red flowers', snapshot: snapshot)).to eq([])
    end

    it 'leaves out a stack in a worn trash bucket' do
      bucket = feed_item('10', 'worn,player', 'a,portable silversteel,bucket', "in_max='50'")
      snapshot = snapshot_of(bucket, feed_item('11', 'in,10', 'some,dried red,flowers', "long='some dried red flowers'"))
      expect(described_class.stacks_named('dried red flowers', snapshot: snapshot)).to eq([])
    end

    it "leaves out a stack in a player's custom_trash_storage receptacle" do
      Lich::DragonRealms::CustomSubstitutions.reset!
      allow(Lich::DragonRealms::CustomSubstitutions)
        .to receive(:get_settings).and_return(OpenStruct.new(custom_trash_storage: ['sarcophagus']))
      sarcophagus = feed_item('13', 'worn,player', 'a,small stone,sarcophagus', "in_max='50'")
      snapshot = snapshot_of(sarcophagus, feed_item('14', 'in,13', 'some,dried red,flowers', "long='some dried red flowers'"))
      expect(described_class.stacks_named('dried red flowers', snapshot: snapshot)).to eq([])
    ensure
      Lich::DragonRealms::CustomSubstitutions.reset!
    end

    it 'leaves out a stack thrown away' do
      snapshot = snapshot_of(duffel, shop_flowers)
      described_class.note_thrown_away('79829034')
      expect(described_class.stacks_named('dried red flowers', snapshot: snapshot)).to eq([])
    end

    it 'leaves out a stack in a hand (not in a container)' do
      snapshot = snapshot_of(feed_item('12', 'righthand,player', 'some,dried red,flowers', "long='some dried red flowers'"))
      expect(described_class.stacks_named('dried red flowers', snapshot: snapshot)).to eq([])
    end

    it 'asks the feed for a listing when given none, and gives nil when the feed gives none' do
      allow(inventory).to receive(:refresh).and_return(nil)
      expect(described_class.stacks_named('dried red flowers')).to be_nil
      expect(inventory).to have_received(:refresh)
    end
  end

  describe '.carried_named' do
    let(:nugget) { feed_item('79862047', 'in,77343474', 'a massive coal,nugget', "long='a massive coal nugget'") }
    let(:alcohol) { feed_item('79860697', 'in,77343474', 'some grain,alcohol', "long='some grain alcohol'") }

    it 'finds a supply by its name\'s words: the last one its noun, each other one in its full name' do
      snapshot = snapshot_of(duffel, nugget, alcohol)
      expect(described_class.carried_named('coal nugget', snapshot: snapshot).map(&:id)).to eq(['79862047'])
      expect(described_class.carried_named('nugget', snapshot: snapshot).map(&:id)).to eq(['79862047'])
      expect(described_class.carried_named('alcohol', snapshot: snapshot).map(&:id)).to eq(['79860697'])
    end

    it 'ignores a leading article, surrounding space and the case of the name asked for' do
      snapshot = snapshot_of(duffel, nugget, alcohol)
      expect(described_class.carried_named('a coal nugget', snapshot: snapshot).map(&:id)).to eq(['79862047'])
      expect(described_class.carried_named(' A Coal Nugget ', snapshot: snapshot).map(&:id)).to eq(['79862047'])
      expect(described_class.carried_named('some grain alcohol', snapshot: snapshot).map(&:id)).to eq(['79860697'])
    end

    it 'finds one in hand' do
      snapshot = snapshot_of(feed_item('79862047', 'righthand,player', 'a massive coal,nugget', "long='a massive coal nugget'"))
      expect(described_class.carried_named('coal nugget', snapshot: snapshot).map(&:id)).to eq(['79862047'])
    end

    it 'leaves out another noun, a missing word, a noun the name only starts, and a closed container' do
      closed = feed_item('6', 'worn,player', 'a,leather,pouch', "in_max='10' flags='closed'")
      snapshot = snapshot_of(duffel, closed,
                             feed_item('1', 'in,77343474', 'some coal,dust', "long='some coal dust'"),
                             feed_item('2', 'in,77343474', 'a large iron,nugget', "long='a large iron nugget'"),
                             feed_item('3', 'in,77343474', 'a,leather,waterskin', "long='a leather waterskin'"),
                             feed_item('4', 'in,6', 'a massive coal,nugget', "long='a massive coal nugget'"))
      expect(described_class.carried_named('coal nugget', snapshot: snapshot)).to eq([])
      expect(described_class.carried_named('water', snapshot: snapshot)).to eq([])
      expect(described_class.carried_named('', snapshot: snapshot)).to eq([])
    end
  end

  describe '.count_stack' do
    def replies(reply)
      allow(Lich::DragonRealms::DRC).to receive(:bput).and_return(reply)
    end

    it 'reads the count of a stack by its id' do
      replies('You count out 25 pieces of material there.')
      expect(described_class.count_stack('79829034')).to eq(25)
      expect(Lich::DragonRealms::DRC).to have_received(:bput).with('count #79829034', *described_class::STACK_COUNT_REPLIES)
    end

    it 'takes an id given with its "#"' do
      replies('You count out 6 pieces of material there.')
      expect(described_class.count_stack('#79829081')).to eq(6)
      expect(Lich::DragonRealms::DRC).to have_received(:bput).with('count #79829081', *described_class::STACK_COUNT_REPLIES)
    end

    it 'does not take a count someone quotes in the room as the stack\'s reply' do
      speech = 'Bob says, "You count out 25 pieces of material there."'
      expect(described_class::STACK_COUNT_REPLIES.none? { |pattern| pattern.match?(speech) }).to be(true)
    end

    it 'counts a one-piece stack as 1' do
      replies('There is only one part left of the burnt incense.')
      expect(described_class.count_stack('1')).to eq(1)
    end

    it 'counts 0 when nothing has the id or the reply gives no count' do
      replies('I could not find what you were referring to.')
      expect(described_class.count_stack('1')).to eq(0)
      replies('')
      expect(described_class.count_stack('1')).to eq(0)
    end
  end
end
