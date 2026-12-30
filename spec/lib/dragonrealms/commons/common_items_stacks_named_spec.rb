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
    described_class::CraftingContainerSetting.reset!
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

  # lich-5#2756. The real 418-item capture (spec/fixtures/inventory/
  # dr_full_inventory.xml) holds both shapes: a worn eddy #40235966, the
  # only item with an in_selector, with wallets, sewing needles and a beer
  # barrel inside it that carry none; and a worn multi-strapped carryall
  # #40235910 with sewing needles #40235913 and a mortar #40235928 inside it.
  describe '.reachable_feed_item?' do
    let(:capture) { File.read(File.join(FIXTURE_DIR, 'inventory', 'dr_full_inventory.xml')) }

    # Parses the capture, after +edit+ (if any) rewrites its XML, and
    # returns the snapshot.
    #
    # @param edit [Proc, nil] String -> String
    # @return [Lich::Common::Inventory::Snapshot]
    def capture_snapshot(edit = nil)
      inventory.observe(edit ? edit.call(capture.dup) : capture)
      inventory.instance_variable_get(:@snapshot)
    end

    # The capture with +attrs+ added to item +id+'s element.
    #
    # @return [Proc]
    def with_attrs(id, attrs)
      ->(xml) { xml.sub(/(<i id='#{id}' [^>]*?)\/>/) { "#{Regexp.last_match(1)} #{attrs}/>" } }
    end

    # The capture with +items+ appended inside the inventoryManager element.
    #
    # @return [Proc]
    def with_items(*items)
      ->(xml) { xml.sub('</inventoryManager>', "#{items.join}</inventoryManager>") }
    end

    def reachable?(snapshot, id)
      item = snapshot[id]
      raise "no item #{id} in the snapshot" unless item

      described_class.reachable_feed_item?(item)
    end

    context 'with an item in a container inside the eddy' do
      it 'is not reachable: an infuser stone in a leather wallet inside the eddy' do
        snapshot = capture_snapshot
        expect(snapshot['40236439'].parent_item.id).to eq('40235966')
        expect(snapshot['40236439'].in_selector).to be_nil
        expect(reachable?(snapshot, '40236440')).to be(false)
      end

      it 'is not reachable: cotton thread in sewing needles inside the eddy' do
        expect(reachable?(capture_snapshot, '40236442')).to be(false)
      end

      it 'is not reachable: an item in the beer barrel inside the eddy' do
        snapshot = capture_snapshot(with_items(feed_item('99000001', 'in,40236470', 'an,infuser,stone')))
        expect(reachable?(snapshot, '99000001')).to be(false)
      end

      it 'is not reachable in a renamed barrel either, so the eddy, not the trash noun, decides it' do
        renamed = lambda do |xml|
          with_items(feed_item('99000001', 'in,40236470', 'an,infuser,stone')).call(xml.sub('dragonwood beer,barrel', 'dragonwood beer,keg'))
        end
        snapshot = capture_snapshot(renamed)
        expect(snapshot['40236470'].noun).to eq('keg')
        expect(reachable?(snapshot, '99000001')).to be(false)
      end

      it 'leaves every such item out of carried_named and stacks_named' do
        snapshot = capture_snapshot
        expect(described_class.carried_named('infuser stone', snapshot: snapshot)).to eq([])
        expect(described_class.stacks_named('infuser stone', snapshot: snapshot)).to eq([])
        expect(described_class.carried_named('cotton thread', snapshot: snapshot).map(&:id)).not_to include('40236442')
      end
    end

    it 'is not reachable directly in the eddy, as before' do
      expect(reachable?(capture_snapshot, '40236441')).to be(false)
    end

    context 'with an item in an open container inside an ordinary worn container' do
      it 'is reachable: thread in sewing needles, and salve in a mortar, inside the worn carryall' do
        snapshot = capture_snapshot
        expect(reachable?(snapshot, '40235914')).to be(true)
        expect(reachable?(snapshot, '40235929')).to be(true)
      end

      it 'is still found by carried_named, next to the thread directly in the carryall and the pack' do
        ids = described_class.carried_named('cotton thread', snapshot: capture_snapshot).map(&:id)
        expect(ids).to contain_exactly('40235917', '40235914', '40236013')
      end

      it 'is not reachable when the carryall around it is closed' do
        snapshot = capture_snapshot(with_attrs('40235910', "flags='closed'"))
        expect(snapshot['40235913']).not_to be_closed
        expect(reachable?(snapshot, '40235914')).to be(false)
        expect(reachable?(snapshot, '40235917')).to be(false)
      end

      context 'with a pouch inside the sewing needles, three containers deep' do
        let(:in_needles) do
          with_items(feed_item('99000010', 'in,40235913', 'a,leather,pouch', "in_max='10'"),
                     feed_item('99000011', 'in,99000010', 'an,infuser,stone'))
        end

        it 'is reachable while the pouch, the needles and the carryall are all open' do
          expect(reachable?(capture_snapshot(in_needles), '99000011')).to be(true)
        end

        it 'is not reachable when the needles in the middle are closed, though the carryall is open' do
          snapshot = capture_snapshot(->(xml) { with_attrs('40235913', "flags='closed'").call(in_needles.call(xml)) })
          expect(snapshot['40235910']).not_to be_closed
          expect(reachable?(snapshot, '99000011')).to be(false)
        end

        it 'is not reachable when the needles in the middle carry an in_selector' do
          snapshot = capture_snapshot(->(xml) { with_attrs('40235913', "in_selector='my portal in #40235913'").call(in_needles.call(xml)) })
          expect(reachable?(snapshot, '99000011')).to be(false)
        end
      end

      it 'is not reachable when a container further out carries an in_selector' do
        snapshot = capture_snapshot(with_attrs('40235910', "in_selector='my watery portal in #40235910'"))
        expect(reachable?(snapshot, '40235914')).to be(false)
      end

      it "is not reachable when the carryall has a player's custom_trash_storage noun" do
        Lich::DragonRealms::CustomSubstitutions.reset!
        allow(Lich::DragonRealms::CustomSubstitutions)
          .to receive(:get_settings).and_return(OpenStruct.new(custom_trash_storage: ['carryall']))
        expect(reachable?(capture_snapshot, '40235914')).to be(false)
      ensure
        Lich::DragonRealms::CustomSubstitutions.reset!
      end

      it 'is not reachable when the listing lacks the carryall the needles are in' do
        snapshot = capture_snapshot(->(xml) { xml.sub(/<i id='40235910' [^>]*\/>/, '') })
        expect(snapshot['40235910']).to be_nil
        expect(snapshot['40235913'].parent_id).to eq('40235910')
        expect(reachable?(snapshot, '40235914')).to be(false)
      end

      it 'is not reachable when a container is "on" one the listing lacks' do
        snapshot = capture_snapshot(with_items(feed_item('99000012', 'on,88888888', 'a,leather,pouch', "in_max='10'"),
                                               feed_item('99000013', 'in,99000012', 'an,infuser,stone')))
        expect(snapshot['99000012'].parent_item).to be_nil
        expect(reachable?(snapshot, '99000013')).to be(false)
      end

      it 'is still not reachable when it was thrown away' do
        snapshot = capture_snapshot
        described_class.note_thrown_away('40235914')
        expect(reachable?(snapshot, '40235914')).to be(false)
      end
    end

    it 'is reachable in a held open bag, with no container around it' do
      snapshot = capture_snapshot(with_items(feed_item('99000002', 'lefthand,player', 'a,leather,pouch', "in_max='10'"),
                                             feed_item('99000003', 'in,99000002', 'an,infuser,stone')))
      expect(reachable?(snapshot, '99000003')).to be(true)
    end

    it 'gives false, without hanging, for containers whose locs form a cycle' do
      snapshot = snapshot_of(feed_item('1', 'in,2', 'a,leather,pouch', "in_max='10'"),
                             feed_item('2', 'in,1', 'a,leather,pouch', "in_max='10'"),
                             feed_item('3', 'in,1', 'an,infuser,stone'))
      expect(snapshot['1'].parent_item.parent_item).to equal(snapshot['1'])
      expect(reachable?(snapshot, '3')).to be(false)
    end

    it 'gives false for a chain of containers deeper than Inventory::MAX_TREE_DEPTH, true just inside it' do
      depth = Lich::Common::Inventory::MAX_TREE_DEPTH
      chain = ->(n) { (1..n).map { |i| feed_item((900_000 + i).to_s, i == 1 ? 'worn,player' : "in,#{900_000 + i - 1}", 'a,leather,pouch', "in_max='10'") } }
      deep = snapshot_of(*chain.call(depth + 1), feed_item('999999', "in,#{900_001 + depth}", 'an,infuser,stone'))
      expect(reachable?(deep, '999999')).to be(false)
      inventory.reset!
      within = snapshot_of(*chain.call(depth), feed_item('999999', "in,#{900_000 + depth}", 'an,infuser,stone'))
      expect(reachable?(within, '999999')).to be(true)
    end
  end

  describe 'the crafting bag (crafting_container) with a trash can noun' do
    let(:pouch_in) { ->(parent) { feed_item('31', "in,#{parent}", 'a,leather,pouch', "in_max='10'") } }
    let(:flowers_in) { ->(parent) { feed_item('32', "in,#{parent}", 'some,dried red,flowers', "long='some dried red flowers'") } }
    let(:basket) { feed_item('20', 'worn,player', 'a,wicker,basket', "in_max='50'") }
    let(:bucket) { feed_item('21', 'worn,player', 'a,portable silversteel,bucket', "in_max='50'") }

    # The crafting_container setting, and the worn items worn_ref sees.
    #
    # @param name [String, nil]
    # @param worn [Array<Array(String, String, String)>] id, noun, name
    def crafting_container(name, *worn)
      allow(described_class::CraftingContainerSetting).to receive(:get_settings).and_return(OpenStruct.new(crafting_container: name))
      worn.each { |id, noun, obj_name| Lich::Common::GameObj.new_inv(id, noun, obj_name) }
    end

    it 'finds a stack in a pouch in the worn crafting basket' do
      crafting_container('wicker basket', %w[20 basket wicker\ basket])
      snapshot = snapshot_of(basket, pouch_in.call('20'), flowers_in.call('31'))
      expect(described_class.stacks_named('dried red flowers', snapshot: snapshot).map(&:id)).to eq(['32'])
      expect(described_class.carried_named('red flowers', snapshot: snapshot).map(&:id)).to eq(['32'])
    end

    it 'finds a stack directly in the worn crafting basket' do
      crafting_container('wicker basket', %w[20 basket wicker\ basket])
      snapshot = snapshot_of(basket, flowers_in.call('20'))
      expect(described_class.stacks_named('dried red flowers', snapshot: snapshot).map(&:id)).to eq(['32'])
    end

    it 'still leaves out the same pouch in a real trash bucket' do
      crafting_container('wicker basket', %w[20 basket wicker\ basket], %w[21 bucket portable\ silversteel\ bucket])
      snapshot = snapshot_of(basket, bucket, pouch_in.call('21'), flowers_in.call('31'))
      expect(described_class.stacks_named('dried red flowers', snapshot: snapshot)).to eq([])
    end

    it 'leaves out the pouch in a basket that is not the crafting bag' do
      crafting_container('duffel bag', %w[20 basket wicker\ basket], %w[77343474 bag heavy\ silk\ duffel\ bag])
      snapshot = snapshot_of(basket, pouch_in.call('20'), flowers_in.call('31'))
      expect(described_class.stacks_named('dried red flowers', snapshot: snapshot)).to eq([])
    end

    it 'spares no basket when crafting_container names two worn ones' do
      crafting_container('wicker basket', %w[20 basket wicker\ basket], %w[22 basket wicker\ basket])
      second = feed_item('22', 'worn,player', 'a,wicker,basket', "in_max='50'")
      snapshot = snapshot_of(basket, second, pouch_in.call('20'), flowers_in.call('31'))
      expect(described_class.crafting_bag_id).to be_nil
      expect(described_class.stacks_named('dried red flowers', snapshot: snapshot)).to eq([])
    end

    it 'still leaves out a stack in a closed crafting basket, or one with an in_selector' do
      crafting_container('wicker basket', %w[20 basket wicker\ basket])
      closed = feed_item('20', 'worn,player', 'a,wicker,basket', "in_max='50' flags='closed'")
      expect(described_class.stacks_named('dried red flowers', snapshot: snapshot_of(closed, pouch_in.call('20'), flowers_in.call('31')))).to eq([])
      inventory.reset!
      portal = feed_item('20', 'worn,player', 'a,wicker,basket', "in_max='50' in_selector='my portal in #20'")
      expect(described_class.stacks_named('dried red flowers', snapshot: snapshot_of(portal, pouch_in.call('20'), flowers_in.call('31')))).to eq([])
    end

    it 'still leaves out a stack thrown away into the crafting basket' do
      crafting_container('wicker basket', %w[20 basket wicker\ basket])
      snapshot = snapshot_of(basket, flowers_in.call('20'))
      described_class.note_thrown_away('32')
      expect(described_class.stacks_named('dried red flowers', snapshot: snapshot)).to eq([])
    end

    it 'reads the setting once, not once per item or per listing' do
      crafting_container('wicker basket', %w[20 basket wicker\ basket])
      snapshot = snapshot_of(basket, pouch_in.call('20'), flowers_in.call('31'), shop_flowers, duffel)
      described_class.stacks_named('dried red flowers', snapshot: snapshot)
      described_class.carried_named('red flowers', snapshot: snapshot)
      expect(described_class::CraftingContainerSetting).to have_received(:get_settings).once
    end

    it 'reads the setting again once the profiles change (a new settings generation)' do
      saved = $setupfiles
      setup = Struct.new(:profiles_generation).new(1)
      $setupfiles = setup
      crafting_container('wicker basket', %w[20 basket wicker\ basket])
      snapshot_of(basket)
      2.times { described_class.crafting_bag_id }
      setup.profiles_generation = 2
      described_class.crafting_bag_id
      expect(described_class::CraftingContainerSetting).to have_received(:get_settings).twice
    ensure
      $setupfiles = saved
    end

    it 'gives no crafting bag id when settings raise or leave crafting_container unset' do
      [proc { raise StandardError, 'no profile' }, proc { OpenStruct.new }, proc {}].each do |settings|
        described_class::CraftingContainerSetting.reset!
        allow(described_class::CraftingContainerSetting).to receive(:get_settings) { settings.call }
        expect(described_class.crafting_bag_id).to be_nil
      end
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
