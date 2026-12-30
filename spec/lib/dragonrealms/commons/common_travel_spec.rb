# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'timeout'

# Load production code
require File.join(LIB_DIR, 'dragonrealms', 'commons', 'common-travel.rb')
# sell_item builds its command with the real DRCI.item_ref.
require File.join(LIB_DIR, 'dragonrealms', 'commons', 'common-items.rb')

DRCT = Lich::DragonRealms::DRCT unless defined?(DRCT)

RSpec.describe DRCT do
  # A go2 that has already exited by itself: never in the script registry,
  # and not killed from outside walk_to (see DRCT.go2_killed_externally?).
  let(:go2_handle) { double('go2', killed_externally: false) }

  before(:each) do
    Lich::Messaging.clear_messages!
    # Room.room_double defines real methods, so dijkstra accepts the
    # target list production passes it rather than raising ArgumentError.
    allow(Room).to receive(:current).and_return(Room.room_double(id: 19_073))
  end

  # --- Constants -----------------------------------------------------

  describe 'constants' do
    it 'DIRECTION_REVERSE is frozen' do
      expect(DRCT::DIRECTION_REVERSE).to be_frozen
    end

    it 'DIRECTION_REVERSE contains all 10 direction pairs' do
      expect(DRCT::DIRECTION_REVERSE.size).to eq(10)
    end

    it 'DIRECTION_REVERSE is symmetric' do
      DRCT::DIRECTION_REVERSE.each do |dir, rev|
        expect(DRCT::DIRECTION_REVERSE[rev]).to eq(dir)
      end
    end

    it 'SELL_SUCCESS_PATTERNS is frozen' do
      expect(DRCT::SELL_SUCCESS_PATTERNS).to be_frozen
    end

    it 'SELL_FAILURE_PATTERNS is frozen' do
      expect(DRCT::SELL_FAILURE_PATTERNS).to be_frozen
    end

    it 'BUY_PRICE_PATTERNS is frozen' do
      expect(DRCT::BUY_PRICE_PATTERNS).to be_frozen
    end

    it 'BUY_PRICE_PATTERNS all use named capture :amount' do
      DRCT::BUY_PRICE_PATTERNS.each do |pattern|
        expect(pattern.named_captures).to include('amount')
      end
    end

    it 'BUY_NON_PRICE_PATTERNS is frozen' do
      expect(DRCT::BUY_NON_PRICE_PATTERNS).to be_frozen
    end

    it 'ASK_SUCCESS_PATTERNS is frozen' do
      expect(DRCT::ASK_SUCCESS_PATTERNS).to be_frozen
    end

    it 'ASK_FAILURE_PATTERNS is frozen' do
      expect(DRCT::ASK_FAILURE_PATTERNS).to be_frozen
    end
  end

  # --- sell_item -----------------------------------------------------

  describe '.sell_item' do
    before(:each) do
      allow(DRCT).to receive(:walk_to).and_return(true)
    end

    it 'returns false if item not in hands' do
      allow(DRCI).to receive(:in_hands?).with('sword').and_return(false)
      expect(described_class.sell_item(100, 'sword')).to eq(false)
    end

    it 'does not walk_to if item not in hands' do
      allow(DRCI).to receive(:in_hands?).with('sword').and_return(false)
      expect(DRCT).not_to receive(:walk_to)
      DRCT.sell_item(100, 'sword')
    end

    it 'returns true when merchant accepts the item' do
      allow(DRCI).to receive(:in_hands?).with('sword').and_return(true)
      allow(DRC).to receive(:bput).and_return('hands you 50 kronars')
      expect(described_class.sell_item(100, 'sword')).to eq(true)
    end

    it 'returns false when merchant rejects the item' do
      allow(DRCI).to receive(:in_hands?).with('sword').and_return(true)
      allow(DRC).to receive(:bput).and_return("That's not worth anything")
      expect(described_class.sell_item(100, 'sword')).to eq(false)
    end

    it 'returns false for pelt-only merchant' do
      allow(DRCI).to receive(:in_hands?).with('sword').and_return(true)
      allow(DRC).to receive(:bput).and_return('I only deal in pelts')
      expect(described_class.sell_item(100, 'sword')).to eq(false)
    end

    # The SELL command is built with DRCI.item_ref, so it matches what every
    # DRCI verb sends for the same reference.
    describe 'the SELL command' do
      def sold_command(item)
        allow(DRCI).to receive(:in_hands?).with(item).and_return(true)
        sent = nil
        allow(DRC).to receive(:bput) { |cmd, *| sent = cmd; 'hands you 50 kronars' }
        described_class.sell_item(100, item)
        sent
      end

      it 'prefixes a bare noun with "my"' do
        expect(sold_command('sword')).to eq('sell my sword')
      end

      it 'does not double an existing "my"' do
        expect(sold_command('my sword')).to eq('sell my sword')
      end

      it 'sends a #<id> reference without "my" (the game does not parse "my #<id>")' do
        expect(sold_command('#5001')).to eq('sell #5001')
      end
    end
  end

  # --- buy_item ------------------------------------------------------

  describe '.buy_item' do
    before(:each) do
      allow(DRCT).to receive(:walk_to).and_return(true)
    end

    it 'extracts amount from "prepared to offer" pattern and calls fput offer' do
      allow(DRC).to receive(:bput).and_return('prepared to offer it to you for 500 kronars')
      expect(DRCT).to receive(:fput).with('offer 500')
      DRCT.buy_item(100, 'arrow')
    end

    it 'extracts amount from "humble sum" pattern' do
      allow(DRC).to receive(:bput).and_return('Let me but ask the humble sum of 250 coins')
      expect(DRCT).to receive(:fput).with('offer 250')
      DRCT.buy_item(100, 'bolt')
    end

    it 'extracts amount from "it would be just" pattern' do
      allow(DRC).to receive(:bput).and_return('it would be just 100 lirums')
      expect(DRCT).to receive(:fput).with('offer 100')
      DRCT.buy_item(100, 'rope')
    end

    it 'extracts amount from "cost you just" pattern' do
      allow(DRC).to receive(:bput).and_return('cost you just 75 dokoras')
      expect(DRCT).to receive(:fput).with('offer 75')
      DRCT.buy_item(100, 'pouch')
    end

    it 'extracts amount from "copper kronars" pattern' do
      allow(DRC).to receive(:bput).and_return('That will be 300 copper kronars please')
      expect(DRCT).to receive(:fput).with('offer 300')
      DRCT.buy_item(100, 'lockpick')
    end

    it 'does not call fput when "You decide to purchase"' do
      allow(DRC).to receive(:bput).and_return('You decide to purchase')
      expect(DRCT).not_to receive(:fput)
      DRCT.buy_item(100, 'something')
    end

    it 'does not call fput when "Buy what"' do
      allow(DRC).to receive(:bput).and_return('Buy what')
      expect(DRCT).not_to receive(:fput)
      DRCT.buy_item(100, 'nothing')
    end

    it 'does not call fput when bput returns nil' do
      allow(DRC).to receive(:bput).and_return(nil)
      expect(DRCT).not_to receive(:fput)
      DRCT.buy_item(100, 'item')
    end
  end

  # --- ask_for_item? -------------------------------------------------

  describe '.ask_for_item?' do
    before(:each) do
      allow(DRCT).to receive(:walk_to).and_return(true)
    end

    it 'returns true when merchant hands you the item' do
      allow(DRC).to receive(:bput).and_return('hands you a bundle of rope')
      expect(described_class.ask_for_item?(100, 'merchant', 'rope')).to eq(true)
    end

    it 'returns false when merchant does not know about item' do
      allow(DRC).to receive(:bput).and_return('does not seem to know anything about that')
      expect(described_class.ask_for_item?(100, 'merchant', 'widget')).to eq(false)
    end

    it 'returns false when no one to speak to' do
      allow(DRC).to receive(:bput).and_return('To whom are you speaking')
      expect(described_class.ask_for_item?(100, 'nobody', 'rope')).to eq(false)
    end

    it 'returns false for "All I know about"' do
      allow(DRC).to receive(:bput).and_return('All I know about that is...')
      expect(described_class.ask_for_item?(100, 'merchant', 'rope')).to eq(false)
    end
  end

  # --- order_item ----------------------------------------------------

  describe '.order_item' do
    before(:each) do
      allow(DRCT).to receive(:walk_to).and_return(true)
    end

    it 'returns early when not enough coins' do
      allow(DRC).to receive(:bput).and_return("you don't have enough coins")
      expect(DRC).to receive(:bput).once
      DRCT.order_item(100, 5)
    end

    it 'returns nil without a second order when the coins reply is capitalized' do
      allow(DRC).to receive(:bput).and_return("You don't have enough coins")
      expect(DRCT.order_item(100, 5)).to be_nil
      expect(DRC).to have_received(:bput).once
    end

    it 'orders twice on "Just order it again"' do
      allow(DRC).to receive(:bput).and_return('Just order it again', 'takes some coins from you')
      expect(DRC).to receive(:bput).twice
      DRCT.order_item(100, 5)
    end

    # The game's refusal when there is no free hand for the ordered item.
    hands_full = 'You realize your hands are full, and stop.'

    it 'returns the success match unchanged' do
      allow(DRC).to receive(:bput).and_return('Just order it again', 'takes some coins from you')
      expect(DRCT.order_item(100, 5)).to eq('takes some coins from you')
    end

    it 'listens for the hands-full refusal on both orders' do
      allow(DRC).to receive(:bput).and_return('Just order it again', 'takes some coins from you')
      DRCT.order_item(100, 5)
      expect(DRC).to have_received(:bput)
        .with('order 5', 'Just order it again', "you don't have enough coins", DRCT::ORDER_HANDS_FULL_PATTERN).ordered
      expect(DRC).to have_received(:bput)
        .with('order 5', 'takes some coins from you', DRCT::ORDER_HANDS_FULL_PATTERN).ordered
    end

    it 'returns nil, not the refusal or a timeout, when the confirming order finds the hands full' do
      allow(DRC).to receive(:bput).and_return('Just order it again', hands_full)
      expect(DRCT.order_item(100, 5)).to be_nil
      expect(DRC).to have_received(:bput).twice
    end

    it 'returns nil without confirming when the first order finds the hands full' do
      allow(DRC).to receive(:bput).and_return(hands_full)
      expect(DRCT.order_item(100, 5)).to be_nil
      expect(DRC).to have_received(:bput).once
    end

    it "still returns '' when the confirming order times out" do
      allow(DRC).to receive(:bput).and_return('Just order it again', '')
      expect(DRCT.order_item(100, 5)).to eq('')
    end
  end

  describe 'ORDER_HANDS_FULL_PATTERN' do
    it 'matches the verbatim refusal' do
      expect(DRCT::ORDER_HANDS_FULL_PATTERN).to match('You realize your hands are full, and stop.')
    end

    it 'does not match the different refusal ACCEPT gives' do
      expect(DRCT::ORDER_HANDS_FULL_PATTERN).not_to match('Both of your hands are full.')
    end

    it 'does not match the refusal quoted in speech' do
      expect(DRCT::ORDER_HANDS_FULL_PATTERN).not_to match('Mahtra says, "You realize your hands are full, and stop."')
    end
  end

  # --- merchant helpers after a failed walk --------------------------
  #
  # Each helper walks to the merchant first. When walk_to reports that the
  # character did not arrive, the helper must not send its SELL / BUY / ASK /
  # ORDER in whatever room the character is standing in.

  describe 'merchant helpers when walk_to fails' do
    # helper name => [call, value returned on a failed walk, action words]
    helpers = {
      sell_item: [->(room) { DRCT.sell_item(room, 'sword') }, false, 'not selling sword'],
      buy_item: [->(room) { DRCT.buy_item(room, 'arrow') }, nil, 'not buying arrow'],
      ask_for_item?: [->(room) { DRCT.ask_for_item?(room, 'merchant', 'bundling rope') }, false, 'not asking merchant for bundling rope'],
      order_item: [->(room) { DRCT.order_item(room, 5) }, nil, 'not ordering 5']
    }

    before(:each) do
      allow(DRCI).to receive(:in_hands?).with('sword').and_return(true)
      allow(DRC).to receive(:bput).and_return('hands you 50 kronars')
      allow(DRCT).to receive(:fput)
    end

    def failure_messages
      Lich::Messaging.messages.select { |m| m[:type] == 'bold' && m[:message].include?('Could not reach') }
    end

    helpers.each do |name, (call, failed_value, action)|
      describe ".#{name}" do
        context 'when walk_to returns false' do
          before(:each) { allow(DRCT).to receive(:walk_to).with(100).and_return(false) }

          it 'sends nothing to the game' do
            call.call(100)
            expect(DRC).not_to have_received(:bput)
            expect(DRCT).not_to have_received(:fput)
          end

          it "returns #{failed_value.inspect}" do
            expect(call.call(100)).to equal(failed_value)
          end

          it 'says which room it could not reach and what it skipped' do
            call.call(100)
            expect(failure_messages.map { |m| m[:message] }).to eq(["DRCT: Could not reach room 100, so #{action}."])
          end
        end

        context 'when walk_to returns true' do
          before(:each) { allow(DRCT).to receive(:walk_to).with(100).and_return(true) }

          it 'talks to the merchant and reports no failure' do
            call.call(100)
            expect(DRC).to have_received(:bput).at_least(:once)
            expect(failure_messages).to be_empty
          end
        end

        # No walk_to stub from here on: the real walk_to decides.
        context 'with no room (nil), through the real walk_to' do
          it 'sends nothing to the game and says no room was given' do
            expect(call.call(nil)).to equal(failed_value)
            expect(DRC).not_to have_received(:bput)
            expect(failure_messages.map { |m| m[:message] })
              .to eq(["DRCT: Could not reach the shop (no room given), so #{action}."])
          end
        end

        context 'with a map tag that has no rooms' do
          it 'sends nothing to the game and prints one line naming the tag and the skipped action' do
            allow(Map).to receive(:rooms_by_tag).with('pawnshop').and_return([])
            allow(DRCT).to receive(:walk_to).and_call_original
            expect(call.call('pawnshop')).to equal(failed_value)
            expect(DRC).not_to have_received(:bput)
            expect(DRCT).not_to have_received(:walk_to)
            expect(Lich::Messaging.messages.map { |m| m[:message] })
              .to eq(["DRCT: No go2 targets matching 'pawnshop' found, so #{action}."])
          end
        end

        context 'with a map tag whose rooms are all unreachable, through the real walk_to' do
          it "sends nothing to the game and names the tag after walk_to's own reason" do
            allow(Map).to receive(:rooms_by_tag).with('pawnshop').and_return([200])
            allow(Room).to receive(:current).and_return(double('room', id: 100, dijkstra: [nil, {}]))
            expect(call.call('pawnshop')).to equal(failed_value)
            expect(DRC).not_to have_received(:bput)
            expect(failure_messages.map { |m| m[:message] }).to eq(["DRCT: Could not reach a room tagged pawnshop, so #{action}."])
          end
        end

        context 'when go2 never arrives, through the real walk_to' do
          before(:each) do
            allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
            allow(DRC).to receive(:fix_standing)
            allow(DRCT).to receive(:start_go2).and_return(go2_handle)
            allow(Script).to receive(:running).and_return([])
            allow(Script).to receive(:running?).and_return(false)
            allow(XMLData).to receive(:room_description).and_return('A room')
            allow(XMLData).to receive(:room_title).and_return('[Room]')
          end

          it 'gives up on the walk and sends nothing to the game' do
            expect(call.call(999)).to equal(failed_value)
            expect(DRC).not_to have_received(:bput)
            expect(DRCT).to have_received(:start_go2).exactly(DRCT::MAX_WALK_TO_RETRIES + 1).times
          end
        end

        # A shop locked for the night: walk_to gives up without retrying and
        # without a message of its own, so the helper's message is the only one.
        context 'when the shop door is locked, through the real walk_to' do
          before(:each) do
            allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
            allow(DRC).to receive(:fix_standing)
            go2 = double('go2', paused?: false, killed_externally: false)
            running = [go2]
            allow(go2).to receive(:kill) { running.delete(go2) }
            allow(DRCT).to receive(:start_go2).and_return(go2)
            allow(Script).to receive(:running) { running.dup }
            allow(Script).to receive(:running?).and_return(false)
            allow(XMLData).to receive(:room_description).and_return('A room')
            allow(XMLData).to receive(:room_title).and_return('[Room]')
            allow(Flags).to receive(:[]).and_call_original
            allow(Flags).to receive(:[]).with(/\Atravel-closed-shop#\d+\z/).and_return(true)
            allow(DRC).to receive(:bput).with('open door', any_args).and_return('It is locked')
          end

          it 'tries the door once, then sends nothing else to the game' do
            expect(call.call(999)).to equal(failed_value)
            expect(DRC).to have_received(:bput).once
            expect(DRC).to have_received(:bput).with('open door', any_args)
            expect(failure_messages.map { |m| m[:message] }).to eq(["DRCT: Could not reach room 999, so #{action}."])
          end
        end
      end
    end

    # walk_to and the failure message share one tag-vs-id test, so a room
    # walk_to treats as an id is never reported as a tag, and vice versa.
    describe 'tag-vs-id test shared with walk_to' do
      {
        'bank' => true, 'a1' => true, 'Shop 7' => true,
        '100' => false, '' => false, 100 => false, nil => false, :bank => false
      }.each do |room, expected|
        it "map_tag?(#{room.inspect}) is #{expected}" do
          expect(DRCT.send(:map_tag?, room)).to equal(expected)
        end
      end

      it 'reports a digit-only string as a room id, as walk_to reads it' do
        allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
        allow(DRCT).to receive(:tag_to_id)
        allow(DRC).to receive(:fix_standing)
        allow(DRCT).to receive(:start_go2).and_return(go2_handle)
        allow(Script).to receive(:running).and_return([])
        allow(Script).to receive(:running?).and_return(false)
        allow(XMLData).to receive(:room_description).and_return('A room')
        allow(XMLData).to receive(:room_title).and_return('[Room]')

        expect(DRCT.sell_item('999', 'sword')).to eq(false)
        expect(DRCT).not_to have_received(:tag_to_id)
        expect(failure_messages.map { |m| m[:message] }).to eq(['DRCT: Could not reach room 999, so not selling sword.'])
      end

      it 'walk_to and the message both follow map_tag?' do
        allow(DRCT).to receive(:map_tag?).and_call_original
        allow(DRCT).to receive(:map_tag?).with('100').and_return(true)
        allow(Map).to receive(:rooms_by_tag).with('100').and_return([100])
        allow(DRCT).to receive(:tag_to_id).with('100').and_return(nil)

        expect(DRCT.sell_item('100', 'sword')).to eq(false)
        expect(DRCT).to have_received(:tag_to_id).with('100')
        expect(failure_messages.map { |m| m[:message] }).to eq(['DRCT: Could not reach a room tagged 100, so not selling sword.'])
      end
    end

    it 'keeps walk_to_merchant and map_tag? off the public DRCT API' do
      expect(DRCT).not_to respond_to(:walk_to_merchant)
      expect(DRCT).not_to respond_to(:map_tag?)
      expect(DRCT.private_methods).to include(:walk_to_merchant, :map_tag?)
    end

    it 'sell_item still checks the hands before walking' do
      allow(DRCI).to receive(:in_hands?).with('sword').and_return(false)
      allow(DRCT).to receive(:walk_to)
      expect(DRCT.sell_item(100, 'sword')).to eq(false)
      expect(DRCT).not_to have_received(:walk_to)
      expect(failure_messages).to be_empty
    end
  end

  # --- dispose -------------------------------------------------------

  describe '.dispose' do
    it 'returns immediately when item is nil' do
      expect(DRCT).not_to receive(:walk_to)
      expect(DRCI).not_to receive(:dispose_trash)
      DRCT.dispose(nil)
    end

    it 'walks to trash room and disposes when room provided' do
      expect(DRCT).to receive(:walk_to).with(200)
      expect(DRCI).to receive(:dispose_trash).with('junk', nil, nil)
      DRCT.dispose('junk', 200)
    end

    it 'skips walk_to when no trash room provided' do
      expect(DRCT).not_to receive(:walk_to)
      expect(DRCI).to receive(:dispose_trash).with('junk', nil, nil)
      DRCT.dispose('junk')
    end

    it 'passes worn trashcan and verb to dispose_trash' do
      allow(DRCT).to receive(:walk_to)
      expect(DRCI).to receive(:dispose_trash).with('junk', 'bin', 'push')
      DRCT.dispose('junk', 200, 'bin', 'push')
    end
  end

  # --- refill_lockpick_container -------------------------------------

  describe '.refill_lockpick_container' do
    let(:lockpick_type) { 'steel' }
    let(:hometown) { 'Crossing' }
    let(:container) { 'lockpick ring' }
    let(:town_data) { { 'Crossing' => { 'locksmithing' => { 'id' => 19_073 } } } }

    before(:each) do
      # get_data is called as self.get_data inside DRCT module methods, so stub on DRCT directly.
      # (This matches the pattern used by the .get_hometown_target_id tests further below.)
      allow(DRCT).to receive(:get_data).with('town').and_return(town_data)
      allow(DRCT).to receive(:walk_to).and_return(true)
      allow(DRCT).to receive(:buy_item)
      allow(DRC).to receive(:fix_standing)
      allow(XMLData).to receive(:room_exits).and_return([])
    end

    it 'returns immediately when count is 0' do
      expect(DRCI).not_to receive(:put_away_item_unsafe?)

      DRCT.refill_lockpick_container(lockpick_type, hometown, container, 0)
    end

    it 'calls DRCI.put_away_item_unsafe? with on preposition' do
      expect(DRCI).to receive(:put_away_item_unsafe?)
        .with('my lockpick', 'my lockpick ring', 'on')
        .and_return(true)

      DRCT.refill_lockpick_container(lockpick_type, hometown, container, 1)
    end

    it 'buys and stores multiple lockpicks when count > 1' do
      expect(DRCT).to receive(:buy_item).exactly(3).times
      expect(DRCI).to receive(:put_away_item_unsafe?)
        .with('my lockpick', 'my lockpick ring', 'on')
        .exactly(3).times
        .and_return(true)

      DRCT.refill_lockpick_container(lockpick_type, hometown, container, 3)
    end

    it 'breaks and logs error when put_away_item_unsafe? returns false' do
      expect(DRCI).to receive(:put_away_item_unsafe?)
        .with('my lockpick', 'my lockpick ring', 'on')
        .and_return(false)

      DRCT.refill_lockpick_container(lockpick_type, hometown, container, 3)

      expect(Lich::Messaging.messages.last[:type]).to eq('bold')
      expect(Lich::Messaging.messages.last[:message]).to include('DRCT:')
      expect(Lich::Messaging.messages.last[:message]).to include('Failed to put lockpick')
    end

    it 'only buys one lockpick when first put fails' do
      expect(DRCT).to receive(:buy_item).once
      allow(DRCI).to receive(:put_away_item_unsafe?).and_return(false)

      DRCT.refill_lockpick_container(lockpick_type, hometown, container, 5)
    end

    it 'logs error when no locksmith location found' do
      nil_town_data = { 'Crossing' => { 'locksmithing' => { 'id' => nil } } }
      allow(DRCT).to receive(:get_data).with('town').and_return(nil_town_data)

      DRCT.refill_lockpick_container(lockpick_type, hometown, container, 1)

      expect(Lich::Messaging.messages.last[:message]).to include('No locksmith location')
    end

    it 'logs error and returns when could not reach locksmith' do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 999))
      DRCT.refill_lockpick_container(lockpick_type, hometown, container, 1)

      expect(Lich::Messaging.messages.last[:message]).to include('Could not reach locksmith')
    end

    it 'moves out if room has an out exit' do
      allow(DRCI).to receive(:put_away_item_unsafe?).and_return(true)
      allow(XMLData).to receive(:room_exits).and_return(['out', 'north'])
      expect(DRCT).to receive(:move).with('out')

      DRCT.refill_lockpick_container(lockpick_type, hometown, container, 1)
    end
  end

  # --- walk_to -------------------------------------------------------

  describe '.walk_to' do
    it 'returns false for nil target' do
      expect(described_class.walk_to(nil)).to eq(false)
    end

    it 'returns true when already in target room' do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      expect(described_class.walk_to(100)).to eq(true)
    end

    it 'returns true when already in target room (string number)' do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      expect(described_class.walk_to('100')).to eq(true)
    end

    it 'delegates string tags to tag_to_id' do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      expect(DRCT).to receive(:tag_to_id).with('bank').and_return(100)
      expect(described_class.walk_to('bank')).to eq(true)
    end

    it 'returns false when tag_to_id returns nil' do
      allow(DRCT).to receive(:tag_to_id).and_return(nil)
      expect(described_class.walk_to('nonexistent')).to eq(false)
    end

    it 'calls DRC.fix_standing before navigating' do
      allow(DRCT).to receive(:start_go2).and_return(go2_handle)
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      allow(DRC).to receive(:fix_standing)
      allow(Script).to receive(:running).and_return([])
      expect(DRC).to receive(:fix_standing)
      DRCT.walk_to(200, false)
    end

    it 'ensures flags are deleted even if an error occurs' do
      allow(DRCT).to receive(:start_go2).and_return(go2_handle)
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      allow(DRC).to receive(:fix_standing)
      allow(Script).to receive(:running).and_raise(RuntimeError, 'test error')

      expect(Flags).to receive(:delete).with(/\Atravel-closed-shop#\d+\z/)
      expect(Flags).to receive(:delete).with(/\Atravel-engaged#\d+\z/)

      expect { DRCT.walk_to(200) }.to raise_error(RuntimeError, 'test error')
    end

    it 'uses Lich::Messaging.msg instead of echo for failure' do
      allow(DRCT).to receive(:start_go2).and_return(go2_handle)
      call_count = 0
      allow(Room).to receive(:current) do
        call_count += 1
        # First walk_to call: 4 checks at id 100 (not target)
        # Recursive walk_to call: returns 200 (at target)
        OpenStruct.new(id: call_count <= 4 ? 100 : 200)
      end
      allow(DRC).to receive(:fix_standing)
      allow(Script).to receive(:running).and_return([])

      DRCT.walk_to(200, true)

      bold_msgs = Lich::Messaging.messages.select { |m| m[:type] == 'bold' }
      expect(bold_msgs.any? { |m| m[:message].include?('DRCT:') && m[:message].include?('Failed to navigate') }).to eq(true)
    end

    # go2 is started as a child of the walking script, so a caller killed
    # mid-walk does not leave go2 walking the character on by itself.
    describe 'go2 as a child of the calling script' do
      before do
        allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
        allow(DRC).to receive(:fix_standing)
      end

      it 'starts go2 with Script.start_child, forced, toward the target room' do
        allow(Script).to receive(:start_child).and_return(go2_handle)
        allow(Script).to receive(:running).and_return([])

        DRCT.walk_to(200, false)

        expect(Script).to have_received(:start_child).with('go2', '200', { force: true }).once
      end

      it 'stops its own go2, retreats and starts go2 again, forced, when engaged' do
        first = double('first go2', paused?: false, killed_externally: false)
        second = double('second go2', paused?: false, killed_externally: false)
        running = []
        handles = [first, second]
        allow(Script).to receive(:start_child) { handles.shift.tap { |h| running << h } }
        allow(first).to receive(:kill) { running.delete(first) }
        allow(Script).to receive(:running) { running.dup }
        allow(DRC).to receive(:retreat)
        engaged_once = [true]
        allow(Flags).to receive(:[]).and_call_original
        allow(Flags).to receive(:[]).with(/\Atravel-engaged#\d+\z/) { engaged_once.shift }
        # The second go2 finishes after one pass.
        allow(DRCT).to receive(:pause) { running.delete(second) }

        DRCT.walk_to(200, false)

        expect(first).to have_received(:kill).ordered
        expect(DRC).to have_received(:retreat).ordered
        expect(Script).to have_received(:start_child).with('go2', '200', { force: true }).twice
      end

      it 'waits while go2 is hidden (the child of a hidden caller), not only while it is listed as running' do
        go2 = double('go2', paused?: false, killed_externally: false)
        allow(Script).to receive(:start_child).and_return(go2)
        allow(Script).to receive(:running).and_return([])
        hidden_checks = 0
        allow(Script).to receive(:hidden) { (hidden_checks += 1) <= 3 ? [go2] : [] }
        allow(DRCT).to receive(:pause)

        DRCT.walk_to(200, false)

        expect(hidden_checks).to eq(4)
        expect(DRCT).to have_received(:pause).with(0.5).exactly(3).times
      end

      it 'treats a go2 that did not start (nil) as not running' do
        allow(Script).to receive(:start_child).and_return(nil)
        allow(Script).to receive(:running).and_return([nil])

        expect(DRCT.walk_to(200, false)).to eq(false)
      end

      # Script.start_child returns nil from the calling script's own
      # before_dying/at_exit handlers (child admission is closed by then);
      # the walk_to @note documents the result.
      it 'gives up after its retries, returning false, when go2 is never admitted' do
        allow(Script).to receive(:start_child).and_return(nil)
        allow(Script).to receive(:running).and_return([])

        expect(DRCT.walk_to(200)).to eq(false)
        expect(Script).to have_received(:start_child).exactly(DRCT::MAX_WALK_TO_RETRIES + 1).times
      end
    end

    it 'keeps its unresolved-room helpers private' do
      %i[walk_to_current_room walk_to_current_room_id walk_to_killed_failure walk_to_unresolved_failure walk_to_unresolved_message start_go2 go2_active? go2_paused? go2_killed_externally? stop_go2 walk_to_clock].each do |helper|
        expect(DRCT.respond_to?(helper)).to eq(false), "DRCT.#{helper} is public"
        expect(DRCT.respond_to?(helper, true)).to eq(true), "DRCT.#{helper} is missing"
      end
    end
  end

  # --- tag_to_id -----------------------------------------------------

  describe '.tag_to_id' do
    it 'returns nil and logs when no targets found' do
      allow(Map).to receive(:rooms_by_tag).and_return([])
      result = DRCT.tag_to_id('bank')

      expect(result).to be_nil
      expect(Lich::Messaging.messages.last[:type]).to eq('bold')
      expect(Lich::Messaging.messages.last[:message]).to include("No go2 targets matching 'bank'")
    end

    it 'returns current room ID when already at target' do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100, dijkstra: [{}, {}]))
      allow(Map).to receive(:rooms_by_tag).with('bank').and_return([100])

      result = DRCT.tag_to_id('bank')
      expect(result).to eq(100)
    end

    it 'returns nearest room by dijkstra distance' do
      current = OpenStruct.new(id: 1)
      allow(current).to receive(:dijkstra).with([100, 200]).and_return([nil, { 100 => 5, 200 => 10 }])
      allow(Room).to receive(:current).and_return(current)
      room_a = OpenStruct.new(id: 100, tags: ['bank'])
      allow(Map).to receive(:rooms_by_tag).with('bank').and_return([100, 200])
      allow(Map).to receive(:[]).with(100).and_return(room_a)

      result = DRCT.tag_to_id('bank')
      expect(result).to eq(100)
    end

    it 'returns nil and logs when no path found to any target' do
      current = OpenStruct.new(id: 1)
      allow(current).to receive(:dijkstra).with([100]).and_return([nil, {}])
      allow(Room).to receive(:current).and_return(current)
      allow(Map).to receive(:rooms_by_tag).with('bank').and_return([100])

      result = DRCT.tag_to_id('bank')
      expect(result).to be_nil
      expect(Lich::Messaging.messages.last[:message]).to include("Couldn't find a path")
    end

    it 'returns nil and logs when Map[] returns nil for target' do
      current = OpenStruct.new(id: 1)
      allow(current).to receive(:dijkstra).with([100]).and_return([nil, { 100 => 5 }])
      allow(Room).to receive(:current).and_return(current)
      allow(Map).to receive(:rooms_by_tag).with('bank').and_return([100])
      allow(Map).to receive(:[]).with(100).and_return(nil)

      result = DRCT.tag_to_id('bank')
      expect(result).to be_nil
      expect(Lich::Messaging.messages.last[:message]).to include('Something went wrong')
    end

    it 'selects the nearest target when room ids are far apart' do
      current = OpenStruct.new(id: 1)
      allow(current).to receive(:dijkstra).with([12, 999_000])
                                          .and_return([{}, { 12 => 40.0, 999_000 => 2.5 }])
      allow(Room).to receive(:current).and_return(current)
      allow(Map).to receive(:rooms_by_tag).with('bank').and_return([12, 999_000])
      allow(Map).to receive(:[]).with(999_000).and_return(OpenStruct.new(id: 999_000))

      expect(DRCT.tag_to_id('bank')).to eq(999_000)
    end

    it 'drops unreachable targets even at very high room ids' do
      current = OpenStruct.new(id: 1)
      allow(current).to receive(:dijkstra).with([12, 999_000])
                                          .and_return([{}, { 12 => 3.0 }])
      allow(Room).to receive(:current).and_return(current)
      allow(Map).to receive(:rooms_by_tag).with('bank').and_return([12, 999_000])
      allow(Map).to receive(:[]).with(12).and_return(OpenStruct.new(id: 12))

      expect(DRCT.tag_to_id('bank')).to eq(12)
    end

    it 'reads targets from the tag index rather than scanning the room list' do
      # Non-empty so execution runs past the empty-target early return and the
      # trap stays armed through the rest of the method, not just the top.
      current = OpenStruct.new(id: 1)
      allow(current).to receive(:dijkstra).with([100]).and_return([{}, { 100 => 5 }])
      allow(Room).to receive(:current).and_return(current)
      allow(Map).to receive(:rooms_by_tag).with('bank').and_return([100])
      allow(Map).to receive(:[]).with(100).and_return(OpenStruct.new(id: 100))
      allow(Map).to receive(:list).and_raise('tag_to_id must not scan Map.list')

      expect(DRCT.tag_to_id('bank')).to eq(100)
    end

    it 'does not call exit (returns nil instead)' do
      allow(Map).to receive(:rooms_by_tag).and_return([])
      # If exit were called, this would raise SystemExit
      result = DRCT.tag_to_id('bank')
      expect(result).to be_nil
    end

    it 'reports and returns nil when pathfinding fails' do
      current = OpenStruct.new(id: 1)
      allow(current).to receive(:dijkstra).and_return(nil)
      allow(Room).to receive(:current).and_return(current)
      allow(Map).to receive(:rooms_by_tag).with('bank').and_return([12])
      allow(Lich::Messaging).to receive(:msg)

      expect(DRCT.tag_to_id('bank')).to be_nil
      expect(Lich::Messaging).to have_received(:msg).with('bold', /Pathfinding failed/)
    end
  end

  # --- retreat -------------------------------------------------------

  describe '.retreat' do
    it 'calls DRC.retreat when NPCs are present' do
      allow(DRRoom).to receive(:npcs).and_return(['goblin'])
      expect(DRC).to receive(:retreat).with([])
      DRCT.retreat
    end

    it 'skips retreat when no NPCs' do
      allow(DRRoom).to receive(:npcs).and_return([])
      expect(DRC).not_to receive(:retreat)
      DRCT.retreat
    end

    it 'skips retreat when all NPCs are ignored' do
      allow(DRRoom).to receive(:npcs).and_return(['rat'])
      expect(DRC).not_to receive(:retreat)
      DRCT.retreat(['rat'])
    end

    it 'retreats when some NPCs are not ignored' do
      allow(DRRoom).to receive(:npcs).and_return(['goblin', 'rat'])
      expect(DRC).to receive(:retreat).with(['rat'])
      DRCT.retreat(['rat'])
    end
  end

  # --- reverse_path --------------------------------------------------

  describe '.reverse_path' do
    it 'reverses a simple north-east path' do
      expect(described_class.reverse_path(%w[north east])).to eq(%w[west south])
    end

    it 'reverses a single direction' do
      expect(described_class.reverse_path(['up'])).to eq(['down'])
    end

    it 'reverses all diagonal directions' do
      path = %w[northeast northwest southeast southwest]
      expected = %w[northeast northwest southeast southwest]
      expect(described_class.reverse_path(path)).to eq(expected)
    end

    it 'returns empty array for empty path' do
      expect(described_class.reverse_path([])).to eq([])
    end

    it 'returns nil and logs error for unknown direction' do
      result = DRCT.reverse_path(%w[north ne])
      expect(result).to be_nil
      expect(Lich::Messaging.messages.last[:type]).to eq('bold')
      expect(Lich::Messaging.messages.last[:message]).to include("No reverse direction found for 'ne'")
    end

    it 'does not call exit for unknown direction' do
      # If exit were called, this would raise SystemExit
      result = DRCT.reverse_path(['baddir'])
      expect(result).to be_nil
    end

    it 'reverses a complex multi-step path' do
      path = %w[north north east south east up]
      expected = %w[down west north west south south]
      expect(described_class.reverse_path(path)).to eq(expected)
    end
  end

  # --- sort_destinations ---------------------------------------------

  describe '.sort_destinations' do
    it 'sorts rooms by shortest distance' do
      distances = { 100 => 5, 200 => 2, 300 => 8 }
      allow(Map).to receive(:dijkstra).and_return([nil, distances])
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 1))

      result = DRCT.sort_destinations([300, 100, 200])
      expect(result).to eq([200, 100, 300])
    end

    it 'removes unreachable rooms' do
      distances = { 100 => 5 }
      allow(Map).to receive(:dijkstra).and_return([nil, distances])
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 1))

      result = DRCT.sort_destinations([100, 200, 300])
      expect(result).to eq([100])
    end

    it 'converts string IDs to integers' do
      distances = { 100 => 5, 200 => 2 }
      allow(Map).to receive(:dijkstra).and_return([nil, distances])
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 1))

      result = DRCT.sort_destinations(%w[200 100])
      expect(result).to eq([200, 100])
    end

    it 'keeps current room even if nil in distances' do
      distances = {}
      allow(Map).to receive(:dijkstra).and_return([nil, distances])
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))

      result = DRCT.sort_destinations([100, 200])
      expect(result).to eq([100])
    end

    it 'sorts destinations with widely separated room ids' do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 1))
      allow(Map).to receive(:dijkstra).with(1)
                                      .and_return([{}, { 7 => 9.0, 888_000 => 1.0 }])

      expect(DRCT.sort_destinations([888_000, 7])).to eq([888_000, 7])
    end

    it 'sorts without raising when the current room has no distance' do
      # Defensive: dijkstra seeds the source at 0, so this state is not reachable
      # through Map.dijkstra. The delete_if keeps the current room
      # regardless, so the comparator must tolerate a missing distance.
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 1))
      allow(Map).to receive(:dijkstra).with(1).and_return([{}, { 7 => 2.0 }])

      expect { DRCT.sort_destinations([1, 7]) }.not_to raise_error
      expect(DRCT.sort_destinations([1, 7])).to eq([7, 1])
    end

    it 'hands back the requested list when pathfinding fails' do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 1))
      allow(Map).to receive(:dijkstra).with(1).and_return(nil)

      expect(DRCT.sort_destinations([7, 888_000])).to eq([7, 888_000])
    end
  end

  # --- time_to_room --------------------------------------------------

  describe '.time_to_room' do
    it 'returns shortest distance between rooms' do
      allow(Map).to receive(:dijkstra).with(100, 200).and_return([nil, { 200 => 15 }])
      expect(described_class.time_to_room(100, 200)).to eq(15)
    end

    it 'returns nil for unreachable destination' do
      allow(Map).to receive(:dijkstra).with(100, 999).and_return([nil, {}])
      expect(described_class.time_to_room(100, 999)).to be_nil
    end

    it 'reports time to a very high room id' do
      allow(Map).to receive(:dijkstra).with(1, 888_000)
                                      .and_return([{}, { 888_000 => 12.5 }])

      expect(DRCT.time_to_room(1, 888_000)).to eq(12.5)
    end

    it 'normalizes a String destination to an Integer room id' do
      allow(Map).to receive(:dijkstra).with(1, 888_000)
                                      .and_return([{}, { 888_000 => 12.5 }])

      expect(DRCT.time_to_room(1, '888000')).to eq(12.5)
    end

    it 'returns nil without raising when pathfinding fails' do
      allow(Map).to receive(:dijkstra).with(1, 888_000).and_return(nil)

      expect { DRCT.time_to_room(1, 888_000) }.not_to raise_error
      expect(DRCT.time_to_room(1, 888_000)).to be_nil
    end
  end

  # --- get_hometown_target_id ----------------------------------------

  describe '.get_hometown_target_id' do
    it 'returns target ID on first attempt' do
      allow(DRCT).to receive(:get_data).with('town').and_return(
        { 'Crossing' => { 'locksmithing' => { 'id' => 19_073 } } }
      )
      expect(described_class.get_hometown_target_id('Crossing', 'locksmithing')).to eq(19_073)
    end

    it 'retries and returns on second attempt' do
      call_count = 0
      allow(DRCT).to receive(:get_data).with('town') do
        call_count += 1
        if call_count == 1
          { 'Crossing' => {} }
        else
          { 'Crossing' => { 'locksmithing' => { 'id' => 19_073 } } }
        end
      end

      expect(described_class.get_hometown_target_id('Crossing', 'locksmithing')).to eq(19_073)
    end

    it 'returns nil when target does not exist on both attempts' do
      allow(DRCT).to receive(:get_data).with('town').and_return(
        { 'Crossing' => {} }
      )
      expect(described_class.get_hometown_target_id('Crossing', 'nonexistent')).to be_nil
    end
  end

  # --- find_empty_room -----------------------------------------------

  describe '.find_empty_room' do
    before(:each) do
      allow(DRCT).to receive(:walk_to).and_return(true)
      allow(DRRoom).to receive(:pcs).and_return([])
      allow(DRRoom).to receive(:group_members).and_return([])
    end

    it 'returns true when empty room found (no other PCs)' do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      result = DRCT.find_empty_room([100], nil)
      expect(result).to eq(true)
    end

    it 'returns true using predicate when provided' do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      predicate = ->(_attempt) { true }
      result = DRCT.find_empty_room([100], nil, predicate)
      expect(result).to eq(true)
    end

    it 'skips rooms with non-group PCs' do
      allow(Room).to receive(:current).and_return(
        OpenStruct.new(id: 100),
        OpenStruct.new(id: 200)
      )
      allow(DRRoom).to receive(:pcs).and_return(['stranger'], [])
      allow(DRRoom).to receive(:group_members).and_return([])

      result = DRCT.find_empty_room([100, 200], nil)
      expect(result).to eq(true)
    end

    it 'returns false after max_search_attempts' do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      allow(DRRoom).to receive(:pcs).and_return(['stranger'])

      result = DRCT.find_empty_room([100], nil, nil, 0, false, 1)
      expect(result).to eq(false)
    end

    it 'checks mana when min_mana > 0 for non-moon-mage/trader' do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      allow(DRRoom).to receive(:pcs).and_return([])
      allow(DRStats).to receive(:moon_mage?).and_return(false)
      allow(DRStats).to receive(:trader?).and_return(false)
      allow(DRCA).to receive(:perc_mana).and_return(50)

      result = DRCT.find_empty_room([100], nil, nil, 30)
      expect(result).to eq(true)
    end

    it 'skips mana check for moon mages' do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      allow(DRRoom).to receive(:pcs).and_return([])
      allow(DRStats).to receive(:moon_mage?).and_return(true)

      result = DRCT.find_empty_room([100], nil, nil, 100)
      expect(result).to eq(true)
    end

    it 'skips mana check for traders' do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      allow(DRRoom).to receive(:pcs).and_return([])
      allow(DRStats).to receive(:trader?).and_return(true)

      result = DRCT.find_empty_room([100], nil, nil, 100)
      expect(result).to eq(true)
    end

    it 'relaxes mana when strict_mana is false and empty rooms found' do
      call_count = 0
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      allow(DRRoom).to receive(:pcs).and_return([])
      allow(DRStats).to receive(:moon_mage?).and_return(false)
      allow(DRStats).to receive(:trader?).and_return(false)
      allow(DRCA).to receive(:perc_mana) do
        call_count += 1
        call_count <= 1 ? 10 : 10
      end

      result = DRCT.find_empty_room([100], nil, nil, 50, false, 2)
      expect(result).to eq(true)
      expect(Lich::Messaging.messages.any? { |m| m[:message].include?('not with the right mana') }).to eq(true)
    end

    context 'when walk_to gives up on a room' do
      # Room.current stays wherever the last successful walk left the character;
      # walk_to returns false without moving.
      let(:current) { OpenStruct.new(id: 50) }

      before do
        allow(Room).to receive(:current) { current }
        allow(DRCT).to receive(:walk_to) do |room|
          next false if room == 100

          current.id = room
          true
        end
      end

      it 'moves on to the next search room' do
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil) }
        expect(result).to eq(true)
        expect(DRCT).to have_received(:walk_to).with(100).ordered
        expect(DRCT).to have_received(:walk_to).with(200).ordered
      end

      it 'does not check the predicate for the room it never reached' do
        checked = []
        predicate = ->(_attempt) { checked << current.id }
        Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, predicate, 0, false, 1) }
        expect(checked).to eq([200])
      end

      it 'returns false once max_search_attempts is spent when no room is reachable' do
        result = Timeout.timeout(2) { DRCT.find_empty_room([100], nil, nil, 0, false, 1) }
        expect(result).to eq(false)
      end

      it 'walks to the idle room and searches again when no room is reachable' do
        result = Timeout.timeout(2) { DRCT.find_empty_room([100], 300, nil, 0, false, 2) }
        expect(result).to eq(false)
        expect(DRCT).to have_received(:walk_to).with(100).twice
        expect(DRCT).to have_received(:walk_to).with(300).once
      end

      it 'still counts the unreachable room when prioritizing buddies' do
        # 100 is skipped, 200 has nobody: 200 is the last room of the buddy
        # pass, so the search falls back to an empty-room pass and takes 200.
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 0, false, 1, true) }
        expect(result).to eq(true)
        expect(DRCT).to have_received(:walk_to).with(200).twice
      end

      it 'takes a reachable room with a buddy when prioritizing buddies' do
        allow(DRRoom).to receive(:pcs).and_return(['Buddy'])
        allow(UserVars).to receive(:friends).and_return(['Buddy'])
        allow(UserVars).to receive(:hunting_nemesis).and_return([])
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 0, false, 1, true) }
        expect(result).to eq(true)
        expect(DRCT).to have_received(:walk_to).with(200).once
      end
    end

    context 'when the last room of the buddy pass is unreachable' do
      # 200 is the last search room and walk_to always gives up on it; every
      # other room is reachable. Nobody is in any room unless a test says so.
      let(:current) { OpenStruct.new(id: 50) }
      let(:walks) { [] }
      let(:unreachable) { [200] }

      before do
        allow(Room).to receive(:current) { current }
        allow(UserVars).to receive(:friends).and_return(['Buddy'])
        allow(UserVars).to receive(:hunting_nemesis).and_return(['Nemesis'])
        allow(DRCT).to receive(:walk_to) do |room|
          walks << room
          next false if unreachable.include?(room)

          current.id = room
          true
        end
      end

      it 'falls back to the empty-room search in the same attempt' do
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 0, false, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 200, 100])
        expect(Lich::Messaging.messages.map { |m| m[:message] })
          .to include('DRCT: Could not reach last room in list, and found no buddies. Retrying for empty room.')
      end

      it 'does not idle before the empty-room search' do
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], 300, nil, 0, false, 2, true) }
        expect(result).to eq(true)
        expect(walks).not_to include(300)
      end

      it 'uses the predicate only for the empty-room search' do
        checked = []
        predicate = lambda do |attempt|
          checked << [current.id, attempt]
          true
        end
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, predicate, 0, false, 1, true) }
        expect(result).to eq(true)
        expect(checked).to eq([[100, 1]])
      end

      it 'still skips a room with a stranger in the empty-room search' do
        allow(DRRoom).to receive(:pcs) { current.id == 100 ? ['Stranger'] : [] }
        unreachable << 300
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 300, 400, 200], nil, nil, 0, false, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 300, 400, 200, 100, 300, 400])
      end

      it 'returns false after one fallback pass when no room is reachable' do
        result = Timeout.timeout(2) { DRCT.find_empty_room([200], nil, nil, 0, false, 1, true) }
        expect(result).to eq(false)
        expect(walks).to eq([200, 200])
      end

      it 'keeps max_search_attempts as the bound for the empty-room search' do
        unreachable << 100
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], 300, nil, 0, false, 2, true) }
        expect(result).to eq(false)
        # buddy pass, empty-room attempt 1, idle room, empty-room attempt 2
        expect(walks).to eq([100, 200, 100, 200, 300, 100, 200])
      end

      it 'does not start the fallback at an unreachable room before the last one' do
        unreachable.replace([100])
        allow(DRRoom).to receive(:pcs) { current.id == 400 ? ['Buddy'] : [] }
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200, 400], nil, nil, 0, false, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 200, 400])
      end

      it 'takes a buddy room reached before the unreachable last room' do
        allow(DRRoom).to receive(:pcs) { current.id == 100 ? ['Buddy'] : [] }
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 0, false, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100])
      end

      it 'skips a buddy room with a nemesis and still falls back' do
        allow(DRRoom).to receive(:pcs) { current.id == 100 ? %w[Buddy Nemesis] : [] }
        unreachable << 400
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 300, 400, 200], nil, nil, 0, false, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 300, 400, 200, 100, 300])
      end

      it 'does not retry the buddy search on a later attempt' do
        # The fallback search is a fresh call without buddies, so a later
        # unreachable last room is skipped like any other room.
        allow(DRRoom).to receive(:pcs).and_return(['Stranger'])
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], 300, nil, 0, false, 3, true) }
        expect(result).to eq(false)
        expect(walks).to eq([100, 200, 100, 200, 300, 100, 200, 300, 100, 200])
      end

      it 'checks mana with min_mana in the fallback' do
        # 100 is empty but low on mana; 300 has enough. strict_mana keeps the
        # search from relaxing the mana check.
        allow(DRStats).to receive(:moon_mage?).and_return(false)
        allow(DRStats).to receive(:trader?).and_return(false)
        allow(DRCA).to receive(:perc_mana) { current.id == 300 ? 40 : 10 }
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 300, 200], nil, nil, 30, true, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 300, 200, 100, 300])
      end

      it 'keeps strict_mana in the fallback' do
        # No room has enough mana. Without strict_mana the fallback would
        # relax the check and take 100.
        allow(DRStats).to receive(:moon_mage?).and_return(false)
        allow(DRStats).to receive(:trader?).and_return(false)
        allow(DRCA).to receive(:perc_mana).and_return(10)
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 30, true, 1, true) }
        expect(result).to eq(false)
        expect(walks).to eq([100, 200, 100, 200])
      end
    end

    context 'when prioritizing buddies with a predicate' do
      # Every room is reachable. 100 and 200 are the search rooms; the
      # predicate records where it was asked and answers from `accepts`.
      let(:current) { OpenStruct.new(id: 50) }
      let(:walks) { [] }
      let(:asked) { [] }
      let(:accepts) { [] }
      let(:predicate) do
        lambda do |_attempt|
          asked << current.id
          accepts.include?(current.id)
        end
      end

      before do
        allow(Room).to receive(:current) { current }
        allow(UserVars).to receive(:friends).and_return(['Buddy'])
        allow(UserVars).to receive(:hunting_nemesis).and_return([])
        allow(DRCT).to receive(:walk_to) do |room|
          walks << room
          current.id = room
          true
        end
      end

      it 'skips a buddy room the predicate rejects and falls back to the empty-room search' do
        allow(DRRoom).to receive(:pcs) { current.id == 100 ? ['Buddy'] : [] }
        accepts << 200
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, predicate, 0, false, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 200, 200])
        expect(current.id).to eq(200)
      end

      it 'does not ask the predicate again in a buddy room it just rejected' do
        allow(DRRoom).to receive(:pcs) { current.id == 100 ? ['Buddy'] : [] }
        accepts << 200
        Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, predicate, 0, false, 1, true) }
        expect(asked).to eq([100, 200])
      end

      it 'judges a room listed twice per visit, keeping a mana-short visit for the relaxed pass' do
        # 100 is listed twice; the predicate rejects 200 and the first visit
        # to 100 only, so the second visit (mana-short) is the only room the
        # relaxed-mana pass can take.
        visits = 0
        rejecting = lambda do |_attempt|
          asked << current.id
          next false unless current.id == 100

          visits += 1
          visits > 1
        end
        allow(DRRoom).to receive(:pcs) { current.id == 100 ? ['Buddy'] : [] }
        allow(DRStats).to receive(:moon_mage?).and_return(false)
        allow(DRStats).to receive(:trader?).and_return(false)
        allow(DRCA).to receive(:perc_mana).and_return(10)
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200, 100], nil, rejecting, 30, false, 1, true) }
        expect(result).to eq(true)
        expect(current.id).to eq(100)
      end

      it 'counts a skipped room as reached when deciding whether every room is unreachable' do
        # The buddy pass reaches and rejects 100; afterwards 100 can't be
        # reached, and 200 never can.
        allow(DRRoom).to receive(:pcs) { current.id == 100 ? ['Buddy'] : [] }
        buddy_pass_done = false
        allow(DRCT).to receive(:walk_to) do |room|
          walks << room
          reachable = room == 300 || (room == 100 && !buddy_pass_done)
          buddy_pass_done = true if room == 200
          current.id = room if reachable
          reachable
        end
        Timeout.timeout(2) { DRCT.find_empty_room([100, 200], 300, predicate, 0, false, Float::INFINITY, true) }
        searches = Lich::Messaging.messages.map { |m| m[:message] }.grep(/Search attempt/).size
        # The buddy pass, then attempt 1 (100 skipped counts as reached), then
        # three unreachable attempts before giving up.
        expect(searches).to eq(5)
      end

      it 'does not ask the predicate again in a rejected buddy room during the relaxed-mana pass' do
        # 100 has a buddy the predicate rejects; 200 is accepted but short on
        # mana, so the search relaxes mana and passes again without idling.
        allow(DRRoom).to receive(:pcs) { current.id == 100 ? ['Buddy'] : [] }
        allow(DRStats).to receive(:moon_mage?).and_return(false)
        allow(DRStats).to receive(:trader?).and_return(false)
        allow(DRCA).to receive(:perc_mana).and_return(10)
        accepts << 200
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, predicate, 30, false, 1, true) }
        expect(result).to eq(true)
        expect(asked).to eq([100, 200, 200])
        expect(current.id).to eq(200)
      end

      it 'keeps the public signature to the seven positional arguments' do
        expect(DRCT.method(:find_empty_room).parameters.map(&:first)).to eq(%i[req req opt opt opt opt opt])
        expect(DRCT.respond_to?(:find_empty_room_search)).to be false
      end

      it 'asks again in that room on a later search attempt' do
        allow(DRRoom).to receive(:pcs) { current.id == 100 ? ['Buddy'] : [] }
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], 300, predicate, 0, false, 2, true) }
        expect(result).to eq(false)
        expect(asked).to eq([100, 200, 100, 200])
      end

      it 'asks the predicate only in rooms with a buddy during the buddy pass' do
        allow(DRRoom).to receive(:pcs) { current.id == 200 ? ['Buddy'] : [] }
        accepts << 200
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, predicate, 0, false, 1, true) }
        expect(result).to eq(true)
        expect(asked).to eq([200])
        expect(walks).to eq([100, 200])
      end

      it 'still takes the first buddy room the predicate accepts' do
        allow(DRRoom).to receive(:pcs) { ['Buddy'] }
        accepts.push(100, 200)
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, predicate, 0, false, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100])
      end

      it 'says the last buddy room did not suit, not that it had no buddies' do
        allow(DRRoom).to receive(:pcs) { current.id == 200 ? ['Buddy'] : [] }
        Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, predicate, 0, false, 1, true) }
        messages = Lich::Messaging.messages.map { |m| m[:message] }
        expect(messages).to include('DRCT: Reached last room in list, and found buddies but the room did not suit. Retrying for empty room.')
        expect(messages.grep(/found no buddies/)).to be_empty
      end
    end

    context 'when the last room of the buddy pass has a nemesis' do
      # Every room is reachable. 200 is the last search room; nobody is in any
      # room unless a test says so.
      let(:current) { OpenStruct.new(id: 50) }
      let(:walks) { [] }

      before do
        allow(Room).to receive(:current) { current }
        allow(UserVars).to receive(:friends).and_return(['Buddy'])
        allow(UserVars).to receive(:hunting_nemesis).and_return(['Nemesis'])
        allow(DRCT).to receive(:walk_to) do |room|
          walks << room
          current.id = room
          true
        end
      end

      it 'falls back in the same attempt when the last room has only a nemesis' do
        allow(DRRoom).to receive(:pcs) { current.id == 200 ? ['Nemesis'] : [] }
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 0, false, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 200, 100])
        expect(Lich::Messaging.messages.map { |m| m[:message] })
          .to include('DRCT: Reached last room in list, and found no buddies. Retrying for empty room.')
      end

      it 'falls back in the same attempt when the last room has a buddy and a nemesis' do
        allow(DRRoom).to receive(:pcs) { current.id == 200 ? %w[Buddy Nemesis] : [] }
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 0, false, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 200, 100])
      end

      it 'says the last room had buddies and a nemesis, not that it had no buddies' do
        allow(DRRoom).to receive(:pcs) { current.id == 200 ? %w[Buddy Nemesis] : [] }
        Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 0, false, 1, true) }
        messages = Lich::Messaging.messages.map { |m| m[:message] }
        expect(messages).to include('DRCT: Reached last room in list, and found buddies but also a nemesis. Retrying for empty room.')
        expect(messages.grep(/found no buddies/)).to be_empty
      end

      it 'checks the nemesis before mana in a last room with a buddy and a nemesis' do
        allow(DRRoom).to receive(:pcs) { current.id == 200 ? %w[Buddy Nemesis] : [] }
        allow(DRStats).to receive(:moon_mage?).and_return(false)
        allow(DRStats).to receive(:trader?).and_return(false)
        allow(DRCA).to receive(:perc_mana).and_return(10)
        Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 30, true, 1, true) }
        messages = Lich::Messaging.messages.map { |m| m[:message] }
        expect(messages).to include('DRCT: Reached last room in list, and found buddies but also a nemesis. Retrying for empty room.')
        expect(messages.grep(/not the right mana/)).to be_empty
      end

      it 'describes only the last room when an earlier room had a buddy and a nemesis' do
        allow(DRRoom).to receive(:pcs) { current.id == 100 ? %w[Buddy Nemesis] : [] }
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 0, false, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 200, 100, 200])
        messages = Lich::Messaging.messages.map { |m| m[:message] }
        expect(messages).to include('DRCT: Reached last room in list, and found no buddies. Retrying for empty room.')
        expect(messages.grep(/also a nemesis/)).to be_empty
      end

      it 'does not report a nemesis alone in the last room as buddies with a nemesis' do
        allow(DRRoom).to receive(:pcs) { current.id == 200 ? ['Nemesis'] : [] }
        Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 0, false, 1, true) }
        messages = Lich::Messaging.messages.map { |m| m[:message] }
        expect(messages.grep(/also a nemesis/)).to be_empty
      end

      it 'does not idle before the empty-room search' do
        allow(DRRoom).to receive(:pcs) { current.id == 200 ? ['Nemesis'] : [] }
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], 300, nil, 0, false, 2, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 200, 100])
      end

      it 'never takes the nemesis room in the fallback' do
        allow(DRRoom).to receive(:pcs) { current.id == 200 ? ['Nemesis'] : ['Stranger'] }
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 0, false, 1, true) }
        expect(result).to eq(false)
        expect(walks).to eq([100, 200, 100, 200])
      end

      it 'checks mana with min_mana in the fallback' do
        allow(DRRoom).to receive(:pcs) { current.id == 200 ? ['Nemesis'] : [] }
        allow(DRStats).to receive(:moon_mage?).and_return(false)
        allow(DRStats).to receive(:trader?).and_return(false)
        allow(DRCA).to receive(:perc_mana) { current.id == 300 ? 40 : 10 }
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 300, 200], nil, nil, 30, true, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 300, 200, 100, 300])
      end

      it 'still takes a buddy room without a nemesis before the last room' do
        allow(DRRoom).to receive(:pcs) do
          { 100 => %w[Buddy Nemesis], 300 => ['Buddy'], 200 => ['Nemesis'] }.fetch(current.id, [])
        end
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 300, 200], nil, nil, 0, false, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 300])
      end
    end

    context 'when the last room of the buddy pass is short on mana' do
      # Every room is reachable. 200 is the last search room and holds a buddy
      # with too little mana; 100 is empty with enough mana unless a test says
      # otherwise. min_mana is 30.
      let(:current) { OpenStruct.new(id: 50) }
      let(:walks) { [] }
      let(:mana) { { 100 => 50, 200 => 10 } }
      let(:messages) { Lich::Messaging.messages.map { |m| m[:message] } }
      let(:new_message) { 'DRCT: Reached last room in list, and found buddies but not the right mana. Retrying for empty room.' }

      before do
        allow(Room).to receive(:current) { current }
        allow(UserVars).to receive(:friends).and_return(['Buddy'])
        allow(UserVars).to receive(:hunting_nemesis).and_return(['Nemesis'])
        allow(DRRoom).to receive(:pcs) { current.id == 200 ? ['Buddy'] : [] }
        allow(DRStats).to receive(:moon_mage?).and_return(false)
        allow(DRStats).to receive(:trader?).and_return(false)
        allow(DRCA).to receive(:perc_mana) { mana.fetch(current.id) }
        allow(DRCT).to receive(:walk_to) do |room|
          walks << room
          current.id = room
          true
        end
      end

      it 'falls back in the same attempt with strict_mana and takes the empty room with mana' do
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 30, true, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 200, 100])
        expect(messages).to include(new_message)
        expect(messages.grep(/found no buddies/)).to be_empty
      end

      it 'falls back with strict_mana and no idle room even with unlimited attempts' do
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 30, true, Float::INFINITY, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 200, 100])
      end

      it 'does not idle before the empty-room search with strict_mana' do
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], 300, nil, 30, true, 2, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 200, 100])
      end

      it 'keeps strict_mana in the fallback and never takes a room short on mana' do
        mana[100] = 10
        accept_all = ->(_attempt) { true }
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, accept_all, 30, true, 1, true) }
        expect(result).to eq(false)
        expect(walks).to eq([100, 200, 100, 200])
        expect(messages.grep(/not with the right mana/)).to be_empty
      end

      it 'takes the buddy room in the fallback when the predicate accepts it and its mana is enough' do
        # The buddy pass reads 10 mana in 200; by the fallback it reads 40.
        reads = Hash.new(0)
        allow(DRCA).to receive(:perc_mana) do
          reads[current.id] += 1
          current.id == 200 && reads[200] > 1 ? 40 : 10
        end
        accept_all = ->(_attempt) { true }
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, accept_all, 30, true, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 200, 100, 200])
      end

      it 'falls back without strict_mana and takes the empty room with mana, not the first empty room' do
        # 100 is empty but short on mana, 150 is empty with enough, 200 is the
        # buddy room short on mana. Buddies off would take 150.
        allow(DRRoom).to receive(:pcs) { current.id == 200 ? ['Buddy'] : [] }
        mana.replace(100 => 10, 150 => 50, 200 => 10)
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 150, 200], nil, nil, 30, false, 1, true) }
        expect(result).to eq(true)
        expect(current.id).to eq(150)
        expect(walks).to eq([100, 150, 200, 100, 150])
        expect(messages).to include(new_message)
        expect(messages.grep(/Going to use those anyway/)).to be_empty
      end

      it 'takes the same room as buddies off without strict_mana' do
        allow(DRRoom).to receive(:pcs) { current.id == 200 ? ['Buddy'] : [] }
        mana.replace(100 => 10, 150 => 50, 200 => 10)
        Timeout.timeout(2) { DRCT.find_empty_room([100, 150, 200], nil, nil, 30, false, 1, false) }
        off_room = current.id
        current.id = 50
        Timeout.timeout(2) { DRCT.find_empty_room([100, 150, 200], nil, nil, 30, false, 1, true) }
        expect(current.id).to eq(off_room)
      end

      it 'relaxes mana in the fallback without strict_mana only when no room has enough' do
        mana[100] = 10
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 30, false, 1, true) }
        expect(result).to eq(true)
        expect(current.id).to eq(100)
        expect(walks).to eq([100, 200, 100, 200, 100])
        expect(messages).to include(new_message)
        expect(messages.grep(/not with the right mana\. Going to use those anyway/).size).to eq(1)
      end

      it 'does not claim empty rooms without strict_mana when only buddy rooms were short on mana' do
        # The default predicate rejects a friend's room, so the fallback finds
        # no empty room and no mana relaxation applies.
        allow(DRRoom).to receive(:pcs).and_return(['Buddy'])
        mana.replace(100 => 10, 200 => 10)
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 30, false, 1, true) }
        expect(result).to eq(false)
        expect(walks).to eq([100, 200, 100, 200])
        expect(messages).to include(new_message)
        expect(messages.grep(/Going to use those anyway/)).to be_empty
      end

      it 'takes a last buddy room with enough mana' do
        mana[200] = 30
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 30, true, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 200])
      end

      it 'keeps the existing message when an earlier buddy room is short on mana and the last has no buddy' do
        allow(DRRoom).to receive(:pcs) { current.id == 100 ? ['Buddy'] : [] }
        mana.replace(100 => 10, 200 => 50)
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], nil, nil, 30, true, 1, true) }
        expect(result).to eq(true)
        expect(walks).to eq([100, 200, 100, 200])
        expect(messages).to include('DRCT: Reached last room in list, and found no buddies. Retrying for empty room.')
        expect(messages).not_to include(new_message)
      end
    end

    context 'when a search room is not an Integer room id' do
      # walk_to accepts numeric strings and go2 tags; Room.current.id is an Integer.
      let(:current) { OpenStruct.new(id: 50) }

      before do
        allow(Room).to receive(:current) { current }
      end

      it 'stops after walking to a room given as a numeric string' do
        allow(DRCT).to receive(:walk_to) do |room|
          current.id = room.to_i
          true
        end
        result = Timeout.timeout(2) { DRCT.find_empty_room(['100'], nil) }
        expect(result).to eq(true)
      end

      it 'stops after walking to a room given as a go2 tag' do
        allow(DRCT).to receive(:walk_to) do |_room|
          current.id = 4321
          true
        end
        result = Timeout.timeout(2) { DRCT.find_empty_room(['some_tag'], nil) }
        expect(result).to eq(true)
      end
    end
  end

  describe '.find_empty_room bounds' do
    # Searches with an idle room and the default max_search_attempts
    # (Infinity), as every find_sorted_empty_room caller makes them. Nobody is
    # in any room unless a test says so; walk_to gives up on the rooms in
    # `unreachable` and moves everywhere else.
    let(:current) { OpenStruct.new(id: 50) }
    let(:walks) { [] }
    let(:unreachable) { [] }
    let(:messages) { Lich::Messaging.messages.map { |m| m[:message] } }

    before do
      allow(Room).to receive(:current) { current }
      allow(DRRoom).to receive(:pcs).and_return([])
      allow(DRRoom).to receive(:group_members).and_return([])
      allow(DRCT).to receive(:walk_to) do |room|
        walks << room
        next false if unreachable.include?(room)

        current.id = room
        true
      end
    end

    it 'returns false at once when there are no rooms to search' do
      result = Timeout.timeout(2) { DRCT.find_empty_room([], 300) }
      expect(result).to eq(false)
      expect(walks).to eq([])
      expect(messages).to include('DRCT: No rooms to search, stopping the search.')
    end

    it 'returns false at once when the room list is nil' do
      result = Timeout.timeout(2) { DRCT.find_empty_room(nil, 300) }
      expect(result).to eq(false)
      expect(walks).to eq([])
    end

    it 'returns false at once with no rooms even when prioritizing buddies' do
      result = Timeout.timeout(2) { DRCT.find_empty_room([], 300, nil, 0, false, Float::INFINITY, true) }
      expect(result).to eq(false)
      expect(walks).to eq([])
    end

    it 'stops after three searches that reach no room' do
      unreachable.replace([100, 200])
      result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], 300) }
      expect(result).to eq(false)
      expect(walks).to eq([100, 200, 300, 100, 200, 300, 100, 200])
      expect(messages).to include('DRCT: Could not reach any of the 2 search rooms in 3 searches, stopping the search.')
      expect(messages).not_to include('DRCT: Failed to find an empty room, stopping the search.')
    end

    it 'stops after three searches that reach no room when the idle room is unreachable too' do
      unreachable.replace([100, 300])
      result = Timeout.timeout(2) { DRCT.find_empty_room([100], 300) }
      expect(result).to eq(false)
      expect(walks).to eq([100, 300, 100, 300, 100])
      expect(messages).to include('DRCT: Could not reach the search room in 3 searches, stopping the search.')
    end

    it 'keeps waiting while a room can be reached but is occupied' do
      searches = 0
      allow(DRRoom).to receive(:pcs) { searches > 5 ? [] : ['Stranger'] }
      allow(Lich::Messaging).to receive(:msg).and_call_original
      allow(Lich::Messaging).to receive(:msg).with('plain', /\ADRCT: Search attempt/) { searches += 1 }
      result = Timeout.timeout(2) { DRCT.find_empty_room([100], 300) }
      expect(result).to eq(true)
      expect(walks.count(100)).to eq(6)
      expect(walks.count(300)).to eq(5)
    end

    [[100], [200]].each do |gone|
      it "keeps waiting while only some rooms can be reached (#{gone.first} unreachable)" do
        unreachable.replace(gone)
        searches = 0
        allow(DRRoom).to receive(:pcs) { searches > 4 ? [] : ['Stranger'] }
        allow(Lich::Messaging).to receive(:msg).and_call_original
        allow(Lich::Messaging).to receive(:msg).with('plain', /\ADRCT: Search attempt/) { searches += 1 }
        result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], 300) }
        expect(result).to eq(true)
        expect(searches).to eq(5)
      end
    end

    it 'counts only consecutive searches that reach no room' do
      # Searches 1-2 reach nothing, 3 reaches an occupied 100, 4-5 reach
      # nothing, 6 finds 100 empty: two unreachable runs of two never add up
      # to the bound.
      reachable_on = [3, 6]
      searches = 0
      allow(Lich::Messaging).to receive(:msg).and_call_original
      allow(Lich::Messaging).to receive(:msg).with('plain', /\ADRCT: Search attempt/) do
        searches += 1
        unreachable.replace(reachable_on.include?(searches) ? [] : [100])
      end
      allow(DRRoom).to receive(:pcs) { searches == 3 ? ['Stranger'] : [] }
      result = Timeout.timeout(2) { DRCT.find_empty_room([100], 300) }
      expect(result).to eq(true)
      expect(searches).to eq(6)
    end

    it 'stops at max_search_attempts first when it is smaller than the bound' do
      unreachable.replace([100])
      result = Timeout.timeout(2) { DRCT.find_empty_room([100], 300, nil, 0, false, 2) }
      expect(result).to eq(false)
      expect(walks).to eq([100, 300, 100])
      expect(messages).to include('DRCT: Failed to find an empty room, stopping the search.')
    end

    it 'stops with the unreachable message when max_search_attempts equals the bound' do
      unreachable.replace([100])
      result = Timeout.timeout(2) { DRCT.find_empty_room([100], 300, nil, 0, false, 3) }
      expect(result).to eq(false)
      expect(walks).to eq([100, 300, 100, 300, 100])
      expect(messages).to include('DRCT: Could not reach the search room in 3 searches, stopping the search.')
      expect(messages).not_to include('DRCT: Failed to find an empty room, stopping the search.')
    end

    it 'stops after the buddy pass and three empty-room searches reach no room' do
      unreachable.replace([100, 200])
      allow(UserVars).to receive(:friends).and_return(['Buddy'])
      allow(UserVars).to receive(:hunting_nemesis).and_return([])
      result = Timeout.timeout(2) { DRCT.find_empty_room([100, 200], 300, nil, 0, false, Float::INFINITY, true) }
      expect(result).to eq(false)
      # buddy pass, then three empty-room searches with two idle walks
      expect(walks).to eq([100, 200, 100, 200, 300, 100, 200, 300, 100, 200])
    end

    it 'still takes a low-mana room on the relaxed retry, without idling' do
      # 100 is reachable and empty but low on mana; the relaxed retry takes it.
      allow(DRStats).to receive(:moon_mage?).and_return(false)
      allow(DRStats).to receive(:trader?).and_return(false)
      allow(DRCA).to receive(:perc_mana).and_return(10)
      result = Timeout.timeout(2) { DRCT.find_empty_room([100], 300, nil, 30) }
      expect(result).to eq(true)
      expect(walks).to eq([100, 100])
    end
  end

  # --- find_sorted_empty_room ----------------------------------------

  describe '.find_sorted_empty_room' do
    it 'sorts rooms before searching' do
      distances = { 200 => 2, 100 => 5 }
      allow(Map).to receive(:dijkstra).and_return([nil, distances])
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 1))
      allow(DRCT).to receive(:find_empty_room) do |rooms, _idle, _pred|
        expect(rooms).to eq([200, 100])
        true
      end

      DRCT.find_sorted_empty_room([100, 200], nil)
    end

    context 'through the real search' do
      # sort_destinations keeps only rooms dijkstra can reach from here, then
      # find_empty_room searches them with the crafting callers' idle room and
      # no max_search_attempts.
      let(:current) { OpenStruct.new(id: 1) }
      let(:walks) { [] }
      let(:unreachable) { [] }

      before do
        allow(Room).to receive(:current) { current }
        allow(DRRoom).to receive(:pcs).and_return([])
        allow(DRRoom).to receive(:group_members).and_return([])
        allow(DRCT).to receive(:walk_to) do |room|
          walks << room
          next false if unreachable.include?(room)

          current.id = room
          true
        end
      end

      it 'returns false at once when no search room has a path from here' do
        allow(Map).to receive(:dijkstra).and_return([{}, { 1 => 0 }])
        result = Timeout.timeout(2) { DRCT.find_sorted_empty_room([100, 200], 300) }
        expect(result).to eq(false)
        expect(walks).to eq([])
      end

      it 'returns false when walk_to gives up on every sorted room' do
        allow(Map).to receive(:dijkstra).and_return([{}, { 1 => 0, 100 => 5, 200 => 2 }])
        unreachable.replace([100, 200])
        result = Timeout.timeout(2) { DRCT.find_sorted_empty_room(%w[100 200], 300) }
        expect(result).to eq(false)
        expect(walks).to eq([200, 100, 300, 200, 100, 300, 200, 100])
      end

      it 'still takes the nearest empty room' do
        allow(Map).to receive(:dijkstra).and_return([{}, { 1 => 0, 100 => 5, 200 => 2 }])
        result = Timeout.timeout(2) { DRCT.find_sorted_empty_room([100, 200], 300) }
        expect(result).to eq(true)
        expect(walks).to eq([200])
      end
    end
  end
end
