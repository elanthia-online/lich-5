# frozen_string_literal: true

require_relative '../../../spec_helper'

# Load production code
require File.join(LIB_DIR, 'dragonrealms', 'commons', 'common-items.rb')

# Alias the real module at top level
DRCI = Lich::DragonRealms::DRCI unless defined?(DRCI)

RSpec.describe Lich::DragonRealms::DRCI do
  # Helper to stub game methods
  def stub_bput(response)
    allow(DRC).to receive(:bput).and_return(response)
  end

  describe '.trash_storage' do
    before(:each) do
      Lich::DragonRealms::CustomSubstitutions.reset!
      Lich::Messaging.clear_messages!
    end

    it 'returns the built-in defaults when nothing is configured' do
      expect(described_class.trash_storage).to include('barrel', 'bucket', 'urn')
    end

    it 'merges a player-added receptacle from settings' do
      allow(Lich::DragonRealms::CustomSubstitutions)
        .to receive(:get_settings)
        .and_return(OpenStruct.new(custom_trash_storage: ['sarcophagus']))
      expect(described_class.trash_storage).to include('sarcophagus', 'barrel')
    end

    it 'skips a malformed addition, warns, and keeps the defaults' do
      allow(Lich::DragonRealms::CustomSubstitutions)
        .to receive(:get_settings)
        .and_return(OpenStruct.new(custom_trash_storage: [['not', 'a', 'string']]))
      expect(described_class.trash_storage).to include('barrel')
      expect(Lich::Messaging.messages.map { |m| m[:message] }.join).to include('custom_trash_storage[0] skipped')
    end
  end

  describe 'constants' do
    describe 'TRASH_STORAGE' do
      it 'is a frozen constant' do
        expect(described_class::TRASH_STORAGE).to be_frozen
      end

      it 'contains expected trash receptacles' do
        expect(described_class::TRASH_STORAGE).to include('barrel', 'bucket', 'bin', 'urn')
      end
    end

    describe 'pattern constants' do
      %i[
        DROP_TRASH_SUCCESS_PATTERNS
        DROP_TRASH_FAILURE_PATTERNS
        DROP_TRASH_RETRY_PATTERNS
        GET_ITEM_SUCCESS_PATTERNS
        GET_ITEM_FAILURE_PATTERNS
        WEAR_ITEM_SUCCESS_PATTERNS
        WEAR_ITEM_FAILURE_PATTERNS
        TIE_ITEM_SUCCESS_PATTERNS
        TIE_ITEM_FAILURE_PATTERNS
        UNTIE_ITEM_SUCCESS_PATTERNS
        UNTIE_ITEM_FAILURE_PATTERNS
        REMOVE_ITEM_SUCCESS_PATTERNS
        REMOVE_ITEM_FAILURE_PATTERNS
        PUT_AWAY_ITEM_SUCCESS_PATTERNS
        PUT_AWAY_ITEM_FAILURE_PATTERNS
        PUT_AWAY_ITEM_RETRY_PATTERNS
        STOW_ITEM_SUCCESS_PATTERNS
        STOW_ITEM_FAILURE_PATTERNS
        STOW_ITEM_RETRY_PATTERNS
        RUMMAGE_SUCCESS_PATTERNS
        RUMMAGE_FAILURE_PATTERNS
        TAP_SUCCESS_PATTERNS
        TAP_FAILURE_PATTERNS
        OPEN_CONTAINER_SUCCESS_PATTERNS
        OPEN_CONTAINER_FAILURE_PATTERNS
        CLOSE_CONTAINER_SUCCESS_PATTERNS
        CLOSE_CONTAINER_FAILURE_PATTERNS
        CONTAINER_IS_CLOSED_PATTERNS
        LOWER_SUCCESS_PATTERNS
        LOWER_FAILURE_PATTERNS
        LIFT_SUCCESS_PATTERNS
        LIFT_FAILURE_PATTERNS
        SHEATH_ITEM_SUCCESS_PATTERNS
        SHEATH_ITEM_FAILURE_PATTERNS
        WIELD_ITEM_SUCCESS_PATTERNS
        WIELD_ITEM_FAILURE_PATTERNS
        SWAP_HANDS_SUCCESS_PATTERNS
        SWAP_HANDS_FAILURE_PATTERNS
        UNLOAD_WEAPON_SUCCESS_PATTERNS
        UNLOAD_WEAPON_FAILURE_PATTERNS
        GIVE_ITEM_SUCCESS_PATTERNS
        GIVE_ITEM_FAILURE_PATTERNS
        GIVE_ITEM_NO_COIN_PHRASES
        GIVE_ITEM_NOT_WORKED_PHRASES
        GIVE_ITEM_HOLY_WEAPON_PATTERN
        COUNT_PART_PATTERNS
        BRAID_TOO_LONG_PATTERN
        ACCEPT_SUCCESS_PATTERN
      ].each do |const_name|
        it "#{const_name} is a frozen constant" do
          expect(described_class.const_get(const_name)).to be_frozen
        end
      end
    end

    describe 'REMOVE_ITEM_SUCCESS_PATTERNS' do
      subject(:patterns) { described_class::REMOVE_ITEM_SUCCESS_PATTERNS }

      it 'matches cold-enchanted item removal' do
        expect(patterns.any? { |p| p.match?('A brisk chill leaves you as you remove the gloves') }).to be(true),
                                                                                                       'REMOVE_ITEM_SUCCESS_PATTERNS should include cold-enchanted item removal pattern'
      end

      it 'matches yanking a sling off a belt' do
        line = 'You yank your sling off your belt and place the finger loop of the retention cord over one of your ' \
               'fingers.  You let the release cord rest lightly in the palm of your hand and the pouch dangle loose, ready for loading.'
        expect(patterns.any? { |p| p.match?(line) }).to be(true)
      end
    end

    describe 'LIFT_FAILURE_PATTERNS' do
      subject(:patterns) { described_class::LIFT_FAILURE_PATTERNS }

      it 'matches the both-hands-full refusal' do
        expect(patterns.any? { |p| p.match?('You need a free hand to pick that up.') }).to be(true),
                                                                                           'LIFT_FAILURE_PATTERNS should handle a lift with both hands full'
      end
    end

    describe 'UNTIE_ITEM_FAILURE_PATTERNS' do
      subject(:patterns) { described_class::UNTIE_ITEM_FAILURE_PATTERNS }

      it 'matches "too busy" from combat' do
        expect(patterns.any? { |p| p.match?('You are a little too busy to do that') }).to be(true),
                                                                                          'UNTIE_ITEM_FAILURE_PATTERNS should handle combat-busy responses'
      end

      it 'matches "too busy" from playing music' do
        expect(patterns.any? { |p| p.match?('You are a bit too busy playing your music') }).to be(true),
                                                                                               'UNTIE_ITEM_FAILURE_PATTERNS should handle music-busy responses'
      end
    end
  end

  describe '#item_ref' do
    context 'when value is nil' do
      it 'returns nil for nil input' do
        expect(described_class.item_ref(nil)).to be_nil
      end
    end

    context 'when value already starts with "my "' do
      it 'returns the value unchanged' do
        expect(described_class.item_ref('my sword')).to eq('my sword')
      end

      it 'handles case-insensitive "My "' do
        expect(described_class.item_ref('My sword')).to eq('My sword')
      end

      it 'handles case-insensitive "MY "' do
        expect(described_class.item_ref('MY sword')).to eq('MY sword')
      end
    end

    context 'when value starts with "#" (item ID)' do
      it 'returns the value unchanged' do
        expect(described_class.item_ref('#12345')).to eq('#12345')
      end

      it 'handles ID with container reference' do
        expect(described_class.item_ref('#12345 in #67890')).to eq('#12345 in #67890')
      end
    end

    context 'when value is a plain item name' do
      it 'prefixes with "my "' do
        expect(described_class.item_ref('sword')).to eq('my sword')
      end

      it 'handles item names with adjectives' do
        expect(described_class.item_ref('steel sword')).to eq('my steel sword')
      end

      it 'handles container names' do
        expect(described_class.item_ref('backpack')).to eq('my backpack')
      end
    end

    context 'integration with dispose_trash commands' do
      it 'uses item_ref for item references' do
        # Verify that item_ref is used in dispose_trash by checking the method exists
        expect(described_class).to respond_to(:item_ref)
      end
    end
  end

  # dispose_trash reads the hands around each command, so pin them: the rock
  # in the right hand (get_item_if_not_held? is stubbed to say it is held).
  def stub_rock_in_right_hand
    allow(DRC).to receive(:right_hand).and_return('rock')
    allow(DRC).to receive(:left_hand).and_return(nil)
    allow(GameObj).to receive(:right_hand).and_return(double('right', id: '101', name: 'rock'))
    allow(GameObj).to receive(:left_hand).and_return(double('left', id: nil, name: 'Empty'))
  end

  describe '#dispose_trash' do
    before do
      allow(described_class).to receive(:get_item_if_not_held?).and_return(true)
      allow(Room).to receive(:current).and_return(OpenStruct.new(tags: []))
      allow(DRRoom).to receive(:room_objs).and_return([])
      stub_rock_in_right_hand
    end

    context 'when item is nil' do
      it 'returns nil for nil item' do
        expect(described_class.dispose_trash(nil)).to be_nil
      end
    end

    context 'when dropping succeeds' do
      it 'returns true when drop succeeds' do
        stub_bput('You drop a rock.')
        expect(described_class.dispose_trash('rock')).to be true
      end
    end

    context 'when dropping fails' do
      it 'returns false and logs message' do
        stub_bput("What were you referring to?")
        expect(Lich::Messaging).to receive(:msg).with('bold', /Failed to dispose/)
        expect(described_class.dispose_trash('rock')).to be false
      end
    end

    context 'with worn trashcan' do
      it 'puts item in worn trashcan first' do
        allow(described_class).to receive(:get_item_if_not_held?).and_return(true)
        expect(DRC).to receive(:bput).with(/put my rock in my trashbag/, any_args).and_return('You put your rock in your trashbag.')
        expect(described_class.dispose_trash('rock', 'trashbag')).to be true
      end
    end
  end

  describe '#search?' do
    it 'returns true when item is found' do
      stub_bput('A rock is in your pack.')
      expect(described_class.search?('rock')).to be_truthy
    end

    it 'returns false when item is not found' do
      stub_bput("You can't seem to find anything")
      expect(described_class.search?('rock')).to be_falsey
    end
  end

  describe '#wearing?' do
    before do
      allow(described_class).to receive(:tap).and_return('You tap a cloak that you are wearing.')
    end

    it 'returns true when item is worn' do
      expect(described_class.wearing?('cloak')).to be_truthy
    end

    it 'returns false when item is not worn' do
      allow(described_class).to receive(:tap).and_return('You tap a sword inside your backpack.')
      expect(described_class.wearing?('sword')).to be_falsey
    end
  end

  describe '#inside?' do
    it 'returns true when item is inside container' do
      allow(described_class).to receive(:tap).and_return('You tap a gem inside your pouch.')
      expect(described_class.inside?('gem', 'pouch')).to be_truthy
    end

    it 'returns false when item is not inside' do
      allow(described_class).to receive(:tap).and_return('You tap a gem that you are wearing.')
      expect(described_class.inside?('gem', 'pouch')).to be_falsey
    end
  end

  describe '#exists?' do
    it 'returns true when tap succeeds' do
      allow(described_class).to receive(:tap).and_return('You tap a rock.')
      expect(described_class.exists?('rock')).to be true
    end

    it 'returns false when tap fails' do
      allow(described_class).to receive(:tap).and_return('What were you referring to?')
      expect(described_class.exists?('rock')).to be false
    end
  end

  describe '#tap' do
    context 'when item is nil' do
      it 'returns nil for nil item' do
        expect(described_class.tap(nil)).to be_nil
      end
    end

    it 'taps item without container' do
      expect(DRC).to receive(:bput).with('tap my sword ', any_args).and_return('You tap a sword.')
      described_class.tap('sword')
    end

    it 'taps item from container' do
      expect(DRC).to receive(:bput).with('tap my gem from my pouch', any_args).and_return('You tap a gem.')
      described_class.tap('gem', 'pouch')
    end
  end

  describe '#in_hands?' do
    before do
      allow(DRC).to receive(:left_hand).and_return('sword')
      allow(DRC).to receive(:right_hand).and_return(nil)
    end

    it 'returns true when item is in either hand' do
      expect(described_class.in_hands?('sword')).to be_truthy
    end

    it 'returns false when item is not in hands' do
      allow(DRC).to receive(:left_hand).and_return(nil)
      allow(DRC).to receive(:right_hand).and_return(nil)
      expect(described_class.in_hands?('axe')).to be_falsey
    end
  end

  # "#<id>" references (what DRCI's own item_ref passes through) name one exact
  # item. They contain no noun, so they are matched by the GameObj hand id --
  # never by name, which would also match a same-noun item.
  describe '#in_hand? with a #<id> reference' do
    let(:empty) { double('empty hand', id: nil, name: 'Empty') }

    before do
      allow(GameObj).to receive(:right_hand).and_return(double('right', id: '5001', name: 'encyclopedic almanac'))
      allow(GameObj).to receive(:left_hand).and_return(empty)
      allow(DRC).to receive(:right_hand).and_return('encyclopedic almanac')
      allow(DRC).to receive(:left_hand).and_return(nil)
    end

    it 'is true for the id held in the named hand' do
      expect(described_class.in_hand?('#5001', 'right')).to be true
      expect(described_class.in_hand?('#5001', 'either')).to be true
      expect(described_class.in_hands?('#5001')).to be true
    end

    it 'is false for the other hand' do
      expect(described_class.in_hand?('#5001', 'left')).to be false
    end

    it 'is false for a different id, even when a same-noun item is held' do
      expect(described_class.in_hands?('#5002')).to be false
    end

    it 'never matches an empty hand (placeholder with a nil id)' do
      allow(GameObj).to receive(:right_hand).and_return(empty)
      expect(described_class.in_hands?('#5001')).to be false
    end

    it 'requires the id in both hands for "both"' do
      expect(described_class.in_hand?('#5001', 'both')).to be false
    end

    it 'treats a "#" followed by non-digits as ordinary item text' do
      expect(described_class.in_hand?('#almanac', 'right')).to be false
    end
  end

  describe '#in_hand?' do
    before do
      allow(DRC).to receive(:left_hand).and_return('sword')
      allow(DRC).to receive(:right_hand).and_return('shield')
    end

    context 'with left hand' do
      it 'returns truthy when item matches' do
        expect(described_class.in_hand?('sword', 'left')).to be_truthy
      end

      it 'returns falsey when item does not match' do
        expect(described_class.in_hand?('axe', 'left')).to be_falsey
      end
    end

    context 'with right hand' do
      it 'returns truthy when item matches' do
        expect(described_class.in_hand?('shield', 'right')).to be_truthy
      end
    end

    context 'with either hand' do
      it 'returns truthy when item in left' do
        expect(described_class.in_hand?('sword', 'either')).to be_truthy
      end

      it 'returns truthy when item in right' do
        expect(described_class.in_hand?('shield', 'either')).to be_truthy
      end
    end

    context 'with both hands' do
      it 'returns truthy when same item in both' do
        allow(DRC).to receive(:right_hand).and_return('sword')
        expect(described_class.in_hand?('sword', 'both')).to be_truthy
      end

      it 'returns falsey when different items' do
        expect(described_class.in_hand?('sword', 'both')).to be_falsey
      end
    end

    context 'with invalid hand' do
      it 'returns false and logs message' do
        expect(Lich::Messaging).to receive(:msg).with('bold', /Unknown hand/)
        expect(described_class.in_hand?('sword', 'middle')).to be false
      end
    end

    context 'when item is nil' do
      it 'returns false for nil item' do
        expect(described_class.in_hand?(nil)).to be false
      end
    end
  end

  describe '#count_items' do
    it 'returns 0 when item has no container' do
      allow(described_class).to receive(:tap).and_return('You tap a rock.')
      expect(described_class.count_items('rock')).to eq(0)
    end

    it 'extracts container and counts items' do
      allow(described_class).to receive(:tap).and_return('You tap a gem inside your pouch.')
      # The regex captures 'pouch.' including the period - this is how the original code works
      allow(described_class).to receive(:count_items_in_container).with('gem', 'pouch.').and_return(5)
      expect(described_class.count_items('gem')).to eq(5)
    end
  end

  describe '#count_items_in_container' do
    it 'counts matching items' do
      stub_bput('You rummage through your pouch and see a gem, a gem, and a rock.')
      expect(described_class.count_items_in_container('gem', 'pouch')).to eq(2)
    end
  end

  describe '#stow_hands' do
    it 'stows both hands when occupied' do
      allow(DRC).to receive(:left_hand).and_return('sword')
      allow(DRC).to receive(:right_hand).and_return('shield')
      allow(described_class).to receive(:stow_hand).and_return(true)
      expect(described_class.stow_hands).to be true
    end

    it 'returns true when hands are empty' do
      allow(DRC).to receive(:left_hand).and_return(nil)
      allow(DRC).to receive(:right_hand).and_return(nil)
      expect(described_class.stow_hands).to be true
    end

    # The replies below are sample lines built to match the DRCI pattern each
    # one names (PUT_AWAY_ITEM_FAILURE_PATTERNS /^There isn't any more room in/,
    # PUT_AWAY_ITEM_SUCCESS_PATTERNS /^You put your .* in/); they are not log
    # quotes.
    context 'when the left hand cannot be stowed' do
      let(:sent) { [] }

      before do
        allow(DRC).to receive(:left_hand).and_return('huge shield')
        allow(DRC).to receive(:right_hand).and_return('steel lockpick')
      end

      # Answers each command from +replies+ and records the commands sent.
      def answer(replies)
        allow(DRC).to receive(:bput) do |command, *_patterns|
          sent << command
          replies.fetch(command)
        end
      end

      it 'still stows the right hand and reports false' do
        answer('stow left'  => "There isn't any more room in your backpack.",
               'stow right' => 'You put your lockpick in your backpack.')

        expect(described_class.stow_hands).to be false
        expect(sent).to eq(['stow left', 'stow right'])
      end

      it 'still stows the right hand when the left stow times out with no reply' do
        answer('stow left' => '', 'stow right' => 'You put your lockpick in your backpack.')

        expect(described_class.stow_hands).to be false
        expect(sent).to eq(['stow left', 'stow right'])
      end

      it 'reports false when the left stows but the right does not' do
        answer('stow left'  => 'You put your shield in your backpack.',
               'stow right' => "There isn't any more room in your backpack.")

        expect(described_class.stow_hands).to be false
        expect(sent).to eq(['stow left', 'stow right'])
      end
    end

    it 'stows only the occupied hand' do
      allow(DRC).to receive(:left_hand).and_return(nil)
      allow(DRC).to receive(:right_hand).and_return('steel lockpick')
      expect(described_class).not_to receive(:stow_hand).with('left')
      expect(described_class).to receive(:stow_hand).with('right').and_return(true)

      expect(described_class.stow_hands).to be true
    end
  end

  describe '#stow_hand' do
    context 'when stow succeeds' do
      it 'returns true when hand stows successfully' do
        stub_bput('You put your sword in your pack.')
        expect(described_class.stow_hand('left')).to be true
      end
    end

    context 'when braid is too long' do
      it 'disposes of the braid' do
        allow(DRC).to receive(:bput).and_return('The braided rope is too long')
        allow(DRC).to receive(:get_noun).and_return('rope')
        expect(described_class).to receive(:dispose_trash).with('rope')
        described_class.stow_hand('left')
      end
    end

    context 'when stow fails' do
      it 'returns false when nothing to stow' do
        stub_bput("Stow what?")
        expect(described_class.stow_hand('left')).to be false
      end
    end
  end

  describe '#get_item_if_not_held?' do
    context 'when item is nil' do
      it 'returns false for nil item' do
        expect(described_class.get_item_if_not_held?(nil)).to be false
      end
    end

    context 'when already holding item' do
      it 'returns true without getting' do
        allow(described_class).to receive(:in_hands?).and_return(true)
        expect(described_class).not_to receive(:get_item)
        expect(described_class.get_item_if_not_held?('sword')).to be true
      end
    end

    context 'when not holding item' do
      it 'retrieves item and returns true' do
        allow(described_class).to receive(:in_hands?).and_return(false)
        expect(described_class).to receive(:get_item).with('sword', nil).and_return(true)
        expect(described_class.get_item_if_not_held?('sword')).to be true
      end
    end
  end

  describe '#get_item' do
    context 'with array of containers' do
      it 'tries each container until success' do
        allow(described_class).to receive(:get_item_safe).and_return(false, true)
        expect(described_class.get_item('sword', %w[pack bag])).to be true
      end

      it 'returns false if all containers fail' do
        allow(described_class).to receive(:get_item_safe).and_return(false)
        expect(described_class.get_item('sword', %w[pack bag])).to be false
      end
    end

    context 'with single container' do
      it 'delegates to get_item_safe' do
        expect(described_class).to receive(:get_item_safe).with('sword', 'pack').and_return(true)
        described_class.get_item('sword', 'pack')
      end
    end
  end

  describe '#get_item_safe?' do
    it 'adds my prefix to item' do
      expect(described_class).to receive(:get_item_unsafe).with('my sword', 'my pack').and_return(true)
      described_class.get_item_safe?('sword', 'pack')
    end

    it 'preserves existing my prefix' do
      expect(described_class).to receive(:get_item_unsafe).with('my sword', 'my pack').and_return(true)
      described_class.get_item_safe?('my sword', 'my pack')
    end
  end

  describe '#get_item_unsafe' do
    # Helper to simulate an item appearing in a hand.
    # in_hand? matches DRC.left_hand/right_hand (strings) against
    # DRC::Item.short_regex, so we stub the DRC accessors directly.
    def simulate_item_in_right_hand(noun)
      allow(DRC).to receive(:right_hand).and_return(noun)
    end

    def simulate_item_in_left_hand(noun)
      allow(DRC).to receive(:left_hand).and_return(noun)
    end

    def simulate_empty_hands
      allow(DRC).to receive(:right_hand).and_return(nil)
      allow(DRC).to receive(:left_hand).and_return(nil)
    end

    before do
      simulate_empty_hands
      # Stub sleep to avoid real delays in tests
      allow(described_class).to receive(:sleep)
    end

    # -----------------------------------------------------------------
    # Success: item appears in hand (XML verification)
    # -----------------------------------------------------------------
    context 'when item appears in right hand after get command' do
      it 'returns true' do
        stub_bput('You get a sword.')
        simulate_item_in_right_hand('sword')

        expect(described_class.get_item_unsafe('sword', nil)).to be true
      end
    end

    context 'when item appears in left hand after get command' do
      it 'returns true' do
        stub_bput('You get a shield.')
        simulate_item_in_left_hand('shield')

        expect(described_class.get_item_unsafe('shield', nil)).to be true
      end
    end

    context 'when item noun is extracted from a multi-word name' do
      it 'checks hands for the noun only' do
        stub_bput('You get a red leather backpack.')
        simulate_item_in_right_hand('backpack')

        expect(described_class.get_item_unsafe('red leather backpack', nil)).to be true
      end
    end

    context 'when already holding the item' do
      it 'returns true for "already holding" response' do
        stub_bput('You are already holding that.')
        simulate_item_in_right_hand('sword')

        expect(described_class.get_item_unsafe('sword', nil)).to be true
      end
    end

    # -----------------------------------------------------------------
    # Adversarial: combat false positives (the bug this fix addresses)
    # -----------------------------------------------------------------
    context 'when bput matches a success pattern but item is NOT in hand' do
      it 'returns false for "You get a startling sensation" during combat' do
        stub_bput('You get a startling sensation of dread.')
        simulate_empty_hands

        expect(described_class.get_item_unsafe('almanac', nil)).to be false
      end
    end

    context 'when bput matches "You draw" but it is a wound assessment' do
      it 'returns false when draw matches combat text and item is not in hand' do
        stub_bput("You draw your enemy's wounds.")
        simulate_empty_hands

        expect(described_class.get_item_unsafe('sword', nil)).to be false
      end
    end

    context 'when bput matches "You pick" but it is an ambient message' do
      it 'returns false when item never arrives in hand' do
        stub_bput('You pick at a loose thread on your sleeve.')
        simulate_empty_hands

        expect(described_class.get_item_unsafe('needle', nil)).to be false
      end
    end

    # -----------------------------------------------------------------
    # Failure: item does not appear in hand
    # -----------------------------------------------------------------
    context 'when get fails with "Get what?"' do
      it 'returns false' do
        stub_bput('Get what?')
        simulate_empty_hands

        expect(described_class.get_item_unsafe('sword', nil)).to be false
      end
    end

    context 'when hands are full' do
      it 'returns false' do
        stub_bput('You need a free hand to pick that up.')
        simulate_item_in_right_hand('shield')

        expect(described_class.get_item_unsafe('sword', nil)).to be false
      end
    end

    context 'when item is not yours' do
      it 'returns false' do
        stub_bput('You stop as you realize the sword is not yours.')
        simulate_empty_hands

        expect(described_class.get_item_unsafe('sword', nil)).to be false
      end
    end

    # -----------------------------------------------------------------
    # XML feed lag: item arrives after a short delay
    # -----------------------------------------------------------------
    context 'when item appears in hand after XML feed lag' do
      it 'returns true after polling detects the item' do
        stub_bput('You get a sword.')
        call_count = 0
        # Simulate item appearing on the 3rd in_hands? check
        allow(described_class).to receive(:in_hands?).with('sword') do
          call_count += 1
          call_count >= 3
        end

        expect(described_class.get_item_unsafe('sword', nil)).to be true
      end
    end

    context 'when item never appears despite polling' do
      it 'returns false after exhausting all poll attempts' do
        stub_bput('You get a sword.')
        allow(described_class).to receive(:in_hands?).with('sword').and_return(false)

        expect(described_class.get_item_unsafe('sword', nil)).to be false
      end
    end

    # -----------------------------------------------------------------
    # Container handling
    # -----------------------------------------------------------------
    context 'with a container argument' do
      it 'prepends "from" to the container' do
        simulate_item_in_right_hand('sword')
        expect(DRC).to receive(:bput).with(
          'get sword from pack',
          described_class::GET_ITEM_FAILURE_PATTERNS,
          described_class::GET_ITEM_SUCCESS_PATTERNS
        ).and_return('You get a sword from a leather pack.')

        expect(described_class.get_item_unsafe('sword', 'pack')).to be true
      end
    end

    context 'with a container that already has a preposition' do
      it 'does not double-prepend "from"' do
        simulate_item_in_right_hand('sword')
        expect(DRC).to receive(:bput).with(
          'get sword from my pack',
          described_class::GET_ITEM_FAILURE_PATTERNS,
          described_class::GET_ITEM_SUCCESS_PATTERNS
        ).and_return('You get a sword from a leather pack.')

        expect(described_class.get_item_unsafe('sword', 'from my pack')).to be true
      end
    end

    # -----------------------------------------------------------------
    # Portal fallback
    # -----------------------------------------------------------------
    context 'when container is a portal and item is not in hand' do
      it 'falls back to eddy portal retrieval' do
        stub_bput('Get what?')
        simulate_empty_hands
        allow(described_class).to receive(:get_item_from_eddy_portal?).with('sword', 'portal').and_return(true)

        expect(described_class.get_item_unsafe('sword', 'portal')).to be true
      end
    end

    context 'when container is a portal and portal fallback also fails' do
      it 'returns false' do
        stub_bput('Get what?')
        simulate_empty_hands
        allow(described_class).to receive(:get_item_from_eddy_portal?).with('sword', 'portal').and_return(false)

        expect(described_class.get_item_unsafe('sword', 'portal')).to be false
      end
    end

    context 'when container is not a portal and item is not in hand' do
      it 'does not attempt portal fallback' do
        stub_bput('Get what?')
        simulate_empty_hands
        expect(described_class).not_to receive(:get_item_from_eddy_portal?)

        expect(described_class.get_item_unsafe('sword', 'pack')).to be false
      end
    end

    # -----------------------------------------------------------------
    # "#<id>" references: DRC.get_noun('#5001') is nil, so verifying by noun
    # reported every id GET as a failure -- and from a portal, re-sent the GET
    # through the eddy fallback for an item already in hand.
    # -----------------------------------------------------------------
    context 'with a #<id> reference' do
      let(:empty) { double('empty hand', id: nil, name: 'Empty') }

      before do
        allow(GameObj).to receive(:left_hand).and_return(empty)
        allow(GameObj).to receive(:right_hand).and_return(empty)
      end

      def hold_right(id)
        allow(GameObj).to receive(:right_hand).and_return(double('right', id: id, name: 'encyclopedic almanac'))
        allow(DRC).to receive(:right_hand).and_return('encyclopedic almanac')
      end

      it 'returns true once that id is in hand' do
        allow(DRC).to receive(:bput) { hold_right('5001') && 'You get an encyclopedic almanac from inside your portal.' }

        expect(described_class.get_item_unsafe('#5001', 'my portal')).to be true
      end

      it 'does not re-send the GET through the eddy fallback when it already worked' do
        allow(DRC).to receive(:bput) { hold_right('5001') && 'You get an encyclopedic almanac from inside your portal.' }
        expect(described_class).not_to receive(:get_item_from_eddy_portal?)

        described_class.get_item_unsafe('#5001', 'my portal')
      end

      it 'returns true when the id arrives after XML feed lag' do
        stub_bput('You get an encyclopedic almanac.')
        checks = 0
        allow(GameObj).to receive(:right_hand) do
          checks += 1
          checks >= 6 ? double('right', id: '5001', name: 'encyclopedic almanac') : empty
        end

        expect(described_class.get_item_unsafe('#5001', 'my pack')).to be true
      end

      it 'returns false when a different item (same noun) lands in hand' do
        allow(DRC).to receive(:bput) { hold_right('5002') && 'You get an encyclopedic almanac.' }

        expect(described_class.get_item_unsafe('#5001', 'my pack')).to be false
      end

      it 'returns false and still tries the eddy fallback when nothing arrived from a portal' do
        stub_bput('What were you referring to?')
        expect(described_class).to receive(:get_item_from_eddy_portal?).with('#5001', 'my portal').and_return(false)

        expect(described_class.get_item_unsafe('#5001', 'my portal')).to be false
      end

      it 'works through the public get_item? (item_ref keeps the #)' do
        expect(DRC).to receive(:bput).with('get #5001 from my pack', any_args) { hold_right('5001') && 'You get it.' }

        expect(described_class.get_item?('#5001', 'pack')).to be true
      end

      it 'lets get_item_if_not_held? see the id already in hand without a GET' do
        hold_right('5001')
        expect(DRC).not_to receive(:bput)

        expect(described_class.get_item_if_not_held?('#5001')).to be true
      end
    end
  end

  describe '#tie_item?' do
    context 'when tie succeeds' do
      it 'returns true when item ties to container' do
        stub_bput('You carefully tie your rope to your belt.')
        expect(described_class.tie_item?('rope', 'belt')).to be true
      end
    end

    context 'when attach succeeds' do
      it 'returns true when item attaches' do
        stub_bput('You attach your rope to your belt.')
        expect(described_class.tie_item?('rope', 'belt')).to be true
      end
    end

    context 'when tie fails' do
      it 'returns false when no free ties' do
        stub_bput("There's no more free ties.")
        expect(described_class.tie_item?('rope', 'belt')).to be false
      end
    end

    context 'when the item is already tied' do
      it 'returns true' do
        stub_bput('The soft gem pouch has already been tied off.')
        expect(described_class.tie_item?('soft pouch')).to be true
      end
    end

    context 'when the pouch is empty' do
      it 'returns false -- an empty pouch cannot be tied, so nothing was tied' do
        stub_bput("Tie it off when it's empty?  Why?")
        expect(described_class.tie_item?('soft pouch')).to be false
      end
    end
  end

  describe '#tie_item_result' do
    {
      'You tie up the soft gem pouch.'                => :tied,
      # A bare TIE (no container) ties off; this is a late WEAR reply.
      'You attach a soft gem pouch to your belt.'     => :failed,
      'The soft gem pouch has already been tied off.' => :already_tied,
      "Tie it off when it's empty?  Why?"             => :empty,
      'Tie what?'                                     => :failed,
      ''                                              => :failed,
      # What bput returned on main when a combat line beat the real reply:
      # the matched text of "You must be closer to use tactical abilities...".
      'You must be closer to use tactical abilitie'   => :failed
    }.each do |reply, result|
      it "is #{result.inspect} for #{reply.empty? ? 'no reply (timeout)' : reply.inspect}" do
        stub_bput(reply)
        expect(described_class.tie_item_result('soft pouch')).to eq(result)
      end
    end

    it 'is :tied for "You attach" when tying to a container' do
      stub_bput('You attach your rope to your belt.')
      expect(described_class.tie_item_result('rope', 'belt')).to eq(:tied)
    end

    it 'sends the same command as tie_item?' do
      expect(DRC).to receive(:bput).with('tie my rope to my belt', any_args).and_return('You attach your rope to your belt.')
      described_class.tie_item_result('rope', 'belt')
    end
  end

  describe '#untie_item?' do
    context 'when untie succeeds' do
      it 'returns true when item unties' do
        stub_bput('You untie your rope from your belt.')
        expect(described_class.untie_item?('rope', 'belt')).to be true
      end
    end

    context 'when untie fails' do
      it 'returns false when item not found' do
        stub_bput('Untie what?')
        expect(described_class.untie_item?('rope', 'belt')).to be false
      end
    end
  end

  describe '#wear_item?' do
    context 'when wear succeeds' do
      it 'returns true when item is worn' do
        stub_bput('You put on your cloak.')
        expect(described_class.wear_item?('cloak')).to be true
      end
    end

    context 'when wear fails' do
      it 'returns false when item cannot be worn' do
        stub_bput("You can't wear that.")
        expect(described_class.wear_item?('cloak')).to be false
      end
    end
  end

  describe '#remove_item?' do
    context 'when remove succeeds' do
      it 'returns true when item is removed' do
        stub_bput('You remove a cloak.')
        expect(described_class.remove_item?('cloak')).to be true
      end
    end

    context 'when remove fails' do
      it 'returns false when not wearing item' do
        stub_bput("You aren't wearing that.")
        expect(described_class.remove_item?('cloak')).to be false
      end
    end
  end

  describe '#stow_item?' do
    context 'when stow succeeds' do
      it 'returns true when item stows successfully' do
        stub_bput('You put your sword in your pack.')
        expect(described_class.stow_item?('sword')).to be true
      end
    end

    context 'when stow fails' do
      it 'returns false when nothing to stow' do
        stub_bput('Stow what?')
        expect(described_class.stow_item?('sword')).to be false
      end
    end

    context 'with retry pattern' do
      it 'retries and succeeds after transient failure' do
        allow(DRC).to receive(:bput).and_return('Something appears different about', 'You put your sword in your pack.')
        expect(described_class.stow_item?('sword')).to be true
      end
    end
  end

  describe '#lower_item?' do
    before { allow(DRC).to receive(:right_hand).and_return(nil) }

    context 'when item not in hands' do
      it 'returns false when item not held' do
        allow(DRC).to receive(:left_hand).and_return(nil)
        expect(DRC).not_to receive(:bput)
        expect(described_class.lower_item?('sword')).to be false
      end
    end

    context 'when lower succeeds' do
      it 'returns true when item lowered to ground' do
        allow(DRC).to receive(:left_hand).and_return('sword')
        stub_bput('You lower your sword to the ground.')
        expect(described_class.lower_item?('sword')).to be true
      end
    end

    context 'when lower fails' do
      it 'returns false when not holding anything' do
        allow(DRC).to receive(:left_hand).and_return('sword')
        stub_bput("But you aren't holding anything.")
        expect(described_class.lower_item?('sword')).to be false
      end
    end

    # A "#<id>" has no name to match against DRC.left_hand, so the hand must
    # be picked by id -- otherwise it falls through to 'right' and lowers
    # whatever else is held there.
    context 'with a #<id> reference' do
      before do
        allow(GameObj).to receive(:left_hand).and_return(double('left', id: '5001', name: 'encyclopedic almanac'))
        allow(GameObj).to receive(:right_hand).and_return(double('right', id: '6000', name: 'steel sword'))
        allow(DRC).to receive(:left_hand).and_return('encyclopedic almanac')
        allow(DRC).to receive(:right_hand).and_return('steel sword')
      end

      it 'lowers the left hand when the id is held there' do
        expect(DRC).to receive(:bput).with('lower ground left', any_args).and_return('You lower your almanac to the ground.')
        expect(described_class.lower_item?('#5001')).to be true
      end

      it 'lowers the right hand when the id is held there' do
        expect(DRC).to receive(:bput).with('lower ground right', any_args).and_return('You lower your sword to the ground.')
        expect(described_class.lower_item?('#6000')).to be true
      end

      it 'lowers nothing when the id is in neither hand' do
        expect(DRC).not_to receive(:bput)
        expect(described_class.lower_item?('#7000')).to be false
      end
    end
  end

  describe '#lift?' do
    context 'when lift succeeds' do
      it 'returns true when item picked up' do
        stub_bput('You pick up a sword.')
        expect(described_class.lift?('sword')).to be true
      end
    end

    context 'when lift fails' do
      it 'returns false when no items at feet' do
        stub_bput('There are no items lying at your feet.')
        expect(described_class.lift?('sword')).to be false
      end

      context 'with both hands full' do
        let(:reply) { 'You need a free hand to pick that up.' }
        let(:results) { [] }

        # Mirrors bput: the reply comes back only if a matcher fits it;
        # otherwise bput waits out its timeout and returns ''.
        before do
          allow(DRC).to receive(:bput) do |_command, *matchers|
            results << (matchers.flatten.any? { |m| m.match?(reply) } ? reply : '')
            results.last
          end
        end

        it 'matches the free-hand reply instead of waiting out the timeout' do
          described_class.lift?('cloth')
          expect(DRC).to have_received(:bput).with('lift cloth', anything, anything).once
          expect(results).to eq([reply])
        end

        it 'returns false and stows nothing' do
          expect(described_class).not_to receive(:put_away_item?)
          expect(described_class.lift?('cloth', 'pack')).to be false
        end
      end
    end

    context 'with stow parameter as string' do
      it 'calls put_away_item?' do
        allow(DRC).to receive(:bput).and_return('You pick up a sword.')
        expect(described_class).to receive(:put_away_item?).with('sword', 'pack').and_return(true)
        described_class.lift?('sword', 'pack')
      end
    end

    context 'with stow parameter as true' do
      it 'stows item after lifting when stow is true' do
        allow(DRC).to receive(:bput).and_return('You pick up a sword.')
        expect(described_class).to receive(:stow_item?).with('sword').and_return(true)
        described_class.lift?('sword', true)
      end
    end
  end

  describe '#container_is_empty?' do
    it 'returns true when container is empty' do
      allow(described_class).to receive(:look_in_container).and_return([])
      expect(described_class.container_is_empty?('pack')).to be true
    end

    it 'returns false when container has items' do
      allow(described_class).to receive(:look_in_container).and_return(['sword', 'shield'])
      expect(described_class.container_is_empty?('pack')).to be false
    end
  end

  describe '#rummage_container' do
    context 'when rummage succeeds' do
      it 'returns list of items' do
        stub_bput('You rummage through your pack and see a sword, a shield, and some gems.')
        result = described_class.rummage_container('pack')
        expect(result).to include('sword')
      end
    end

    context 'when rummage fails' do
      it 'returns nil and logs message' do
        stub_bput('I could not find what you were referring to.')
        expect(Lich::Messaging).to receive(:msg).with('bold', /Unable to rummage/)
        expect(described_class.rummage_container('pack')).to be_nil
      end
    end

    context 'when container is closed' do
      it 'tries to open and retry' do
        allow(DRC).to receive(:bput).and_return("That is closed.", 'You rummage through your pack and see a sword.')
        allow(described_class).to receive(:open_container?).and_return(true)
        result = described_class.rummage_container('pack')
        expect(result).to include('sword')
      end
    end
  end

  describe '#look_in_container' do
    context 'when look succeeds' do
      it 'returns list of items' do
        stub_bput('In the pack you see a sword and a shield.')
        result = described_class.look_in_container('pack')
        expect(result).to include('sword')
      end
    end

    context 'when look fails' do
      it 'returns nil and logs message' do
        stub_bput('I could not find what you were referring to.')
        expect(Lich::Messaging).to receive(:msg).with('bold', /Unable to look in/)
        expect(described_class.look_in_container('pack')).to be_nil
      end
    end
  end

  describe '#put_away_item?' do
    context 'with array of containers' do
      it 'tries each container until success' do
        allow(described_class).to receive(:put_away_item_safe?).and_return(false, true)
        expect(described_class.put_away_item?('sword', %w[pack bag])).to be true
      end
    end

    context 'when put succeeds' do
      it 'returns true when item put in container' do
        stub_bput('You put your sword in your pack.')
        expect(described_class.put_away_item?('sword', 'pack')).to be true
      end
    end

    context 'when put fails' do
      it 'returns false when container is full' do
        stub_bput("There isn't any more room in your pack.")
        expect(described_class.put_away_item?('sword', 'pack')).to be false
      end
    end
  end

  describe '#open_container?' do
    context 'when open succeeds' do
      it 'returns true when container opens' do
        stub_bput('You open your pack.')
        expect(described_class.open_container?('pack')).to be true
      end
    end

    context 'when already open' do
      it 'returns true when container already open' do
        stub_bput("It's already open.")
        expect(described_class.open_container?('pack')).to be true
      end

      it 'returns true when the already open message is mid-sentence and lowercase' do
        stub_bput("Using slow movements so as to not compromise your invisibility, you slide your hand into your backpack.  Oh, I guess it's already open.")
        expect(described_class.open_container?('backpack')).to be true
      end
    end

    context 'when open fails' do
      it 'returns false when container not found' do
        stub_bput('Open what?')
        expect(described_class.open_container?('pack')).to be false
      end
    end
  end

  describe '#close_container?' do
    context 'when close succeeds' do
      it 'returns true when container closes' do
        stub_bput('You close your pack.')
        expect(described_class.close_container?('pack')).to be true
      end
    end

    context 'when close fails' do
      it 'returns false when close is not possible' do
        stub_bput("You can't do that.")
        expect(described_class.close_container?('pack')).to be false
      end
    end
  end

  describe '#give_item?' do
    context 'when give succeeds' do
      it 'returns true when offer accepted' do
        stub_bput('Playerone has accepted your offer.')
        expect(described_class.give_item?('Playerone', 'sword')).to be true
      end
    end

    context 'when give fails' do
      it 'returns false when offer declined' do
        stub_bput('Playerone has declined the offer.')
        expect(described_class.give_item?('Playerone', 'sword')).to be false
      end
    end

    context 'with retry pattern' do
      it 'retries and succeeds on second attempt' do
        allow(DRC).to receive(:bput).and_return('GIVE it again', 'Playerone has accepted your offer.')
        allow(described_class).to receive(:waitrt)
        expect(described_class.give_item?('Playerone', 'sword')).to be true
      end
    end
  end

  describe '#accept_item?' do
    context 'when accept succeeds' do
      it 'returns the giver name' do
        stub_bput("You accept Playerone's offer and are now holding a sword.")
        expect(described_class.accept_item?).to eq('Playerone')
      end
    end

    context 'when no offers' do
      it 'returns false when no pending offers' do
        stub_bput('You have no offers')
        expect(described_class.accept_item?).to be false
      end
    end

    context 'when hands full' do
      it 'returns false when hands are full' do
        stub_bput('Both of your hands are full')
        expect(described_class.accept_item?).to be false
      end
    end
  end

  describe '#swap_out_full_gempouch?' do
    let(:adj) { 'leather' }
    let(:noun) { 'pouch' }

    before do
      allow(DRC).to receive(:left_hand).and_return(nil)
      allow(DRC).to receive(:right_hand).and_return(nil)
    end

    context 'when no free hand' do
      it 'returns false and logs message' do
        allow(DRC).to receive(:left_hand).and_return('sword')
        allow(DRC).to receive(:right_hand).and_return('shield')
        expect(Lich::Messaging).to receive(:msg).with('bold', /No free hand/)
        expect(described_class.swap_out_full_gempouch?(adj, noun)).to be false
      end
    end

    context 'when swap succeeds' do
      it 'returns true when pouch swapped successfully' do
        allow(described_class).to receive(:remove_and_stow_pouch?).and_return(true)
        allow(described_class).to receive(:check_belt_for_pouch?).and_return(false)
        allow(described_class).to receive(:get_item?).and_return(true)
        allow(described_class).to receive(:wear_item?).and_return(true)
        expect(described_class.swap_out_full_gempouch?(adj, noun)).to be true
      end
    end

    context 'when remove fails' do
      it 'returns false and logs message' do
        allow(described_class).to receive(:remove_and_stow_pouch?).and_return(false)
        expect(Lich::Messaging).to receive(:msg).with('bold', /Remove and stow pouch routine failed/)
        expect(described_class.swap_out_full_gempouch?(adj, noun)).to be false
      end
    end

    context 'when get spare pouch fails' do
      it 'returns false and logs message' do
        allow(described_class).to receive(:remove_and_stow_pouch?).and_return(true)
        allow(described_class).to receive(:check_belt_for_pouch?).and_return(false)
        allow(described_class).to receive(:get_item?).and_return(false)
        expect(Lich::Messaging).to receive(:msg).with('bold', /No spare pouch found/)
        expect(described_class.swap_out_full_gempouch?(adj, noun)).to be false
      end
    end

    context 'when wear fails' do
      it 'returns false and logs message' do
        allow(described_class).to receive(:remove_and_stow_pouch?).and_return(true)
        allow(described_class).to receive(:check_belt_for_pouch?).and_return(false)
        allow(described_class).to receive(:get_item?).and_return(true)
        allow(described_class).to receive(:wear_item?).and_return(false)
        expect(Lich::Messaging).to receive(:msg).with('bold', /Could not wear new pouch/)
        expect(described_class.swap_out_full_gempouch?(adj, noun)).to be false
      end
    end

    context 'when the new pouch should be tied' do
      before do
        allow(described_class).to receive(:remove_and_stow_pouch?).and_return(true)
        allow(described_class).to receive(:check_belt_for_pouch?).and_return(false)
        allow(described_class).to receive(:get_item?).and_return(true)
        allow(described_class).to receive(:wear_item?).and_return(true)
      end

      it 'does not report a tie failure for a fresh, empty pouch (it cannot be tied yet)' do
        stub_bput("Tie it off when it's empty?  Why?")
        expect(Lich::Messaging).not_to receive(:msg).with('bold', /Could not tie new pouch/)
        expect(described_class.swap_out_full_gempouch?(adj, noun, nil, nil, true)).to be true
      end

      it 'reports a real tie failure, and still succeeds (the pouch is worn)' do
        stub_bput('Tie what?')
        expect(Lich::Messaging).to receive(:msg).with('bold', /Could not tie new pouch/)
        expect(described_class.swap_out_full_gempouch?(adj, noun, nil, nil, true)).to be true
      end
    end
  end

  describe '#remove_and_stow_pouch?' do
    let(:adj) { 'leather' }
    let(:noun) { 'pouch' }

    context 'when remove fails' do
      it 'returns false and logs message' do
        allow(described_class).to receive(:remove_item?).and_return(false)
        expect(Lich::Messaging).to receive(:msg).with('bold', /Unable to remove existing pouch/)
        expect(described_class.remove_and_stow_pouch?(adj, noun)).to be false
      end
    end

    context 'when put_away succeeds' do
      it 'returns true when put away works' do
        allow(described_class).to receive(:remove_item?).and_return(true)
        allow(described_class).to receive(:put_away_item?).and_return(true)
        expect(described_class.remove_and_stow_pouch?(adj, noun, 'container')).to be true
      end
    end

    context 'when put_away fails but stow succeeds' do
      it 'returns true via stow fallback' do
        allow(described_class).to receive(:remove_item?).and_return(true)
        allow(described_class).to receive(:put_away_item?).and_return(false)
        allow(described_class).to receive(:stow_item?).and_return(true)
        expect(described_class.remove_and_stow_pouch?(adj, noun, 'container')).to be true
      end
    end

    context 'when both put_away and stow fail' do
      it 'returns false when all storage fails' do
        allow(described_class).to receive(:remove_item?).and_return(true)
        allow(described_class).to receive(:put_away_item?).and_return(false)
        allow(described_class).to receive(:stow_item?).and_return(false)
        expect(described_class.remove_and_stow_pouch?(adj, noun, 'container')).to be false
      end
    end
  end

  describe '#fill_gem_pouch_with_container' do
    let(:adj) { 'leather' }
    let(:noun) { 'pouch' }
    let(:source) { 'sack' }

    before do
      allow(Flags).to receive(:add)
      allow(Flags).to receive(:delete)
      allow(Flags).to receive(:reset)
      allow(Flags).to receive(:[]).and_return(false)
    end

    it 'adds and deletes flag properly' do
      stub_bput('You fill your pouch.')
      expect(Flags).to receive(:add).with(a_string_starting_with("#{described_class::FILL_POUCH_FULL_FLAG_PREFIX}-"), anything)
      expect(Flags).to receive(:delete).with(a_string_starting_with("#{described_class::FILL_POUCH_FULL_FLAG_PREFIX}-"))
      described_class.fill_gem_pouch_with_container(adj, noun, source)
    end

    context 'when container not found' do
      it 'logs message and returns' do
        stub_bput('Please rephrase that command')
        expect(Lich::Messaging).to receive(:msg).with('bold', /Fill failed/)
        expect(Flags).to receive(:delete).with(a_string_starting_with("#{described_class::FILL_POUCH_FULL_FLAG_PREFIX}-"))
        described_class.fill_gem_pouch_with_container(adj, noun, source)
      end
    end
  end

  # Another script (a hunting script that autoloots gems, say) can keep its own
  # 'pouch-full' flag registered for its whole run and call this method in the
  # middle of it. These examples leave Flags unstubbed, so adds, resets and
  # deletes really change the registry.
  describe '#fill_gem_pouch_with_container alongside another script\'s pouch-full flag' do
    # Real game lines (soft gem pouch, cloth lootsack).
    let(:fill_reply) { 'You fill your soft gem pouch with 2 gems from your cloth lootsack.' }
    let(:pouch_full_line) { 'You think the soft gem pouch is too full to fit another gem into.' }
    let(:other_scripts_pattern) { /You think the .* is too full to fit another gem into/i }

    before do
      # spec_helper stubs these two readers to return {}; the registry is real here.
      allow(Flags).to receive(:matchers).and_call_original
      allow(Flags).to receive(:flags).and_call_original
      allow(described_class).to receive(:tie_gem_pouch?).and_return(true)
    end

    # Stands in for DRParser.check_events on the game thread: every registered
    # flag whose patterns match the line records the match.
    def game_sends(line)
      Flags.matchers.each do |key, regexes|
        match = regexes.lazy.filter_map { |regex| line.match(regex) }.first
        Flags.record_match(key, regexes, match) if match
      end
    end

    it 'leaves the other script\'s pouch-full flag registered with its own pattern' do
      Flags.add('pouch-full', other_scripts_pattern)
      allow(DRC).to receive(:bput).and_return(fill_reply)

      described_class.fill_gem_pouch_with_container('soft gem', 'pouch', 'cloth lootsack')

      expect(Flags.matchers['pouch-full']).to eq([other_scripts_pattern])
      expect(Flags['pouch-full']).to be_falsey
    end

    it 'leaves the other script\'s pouch-full flag set when it was already set' do
      Flags.add('pouch-full', other_scripts_pattern)
      game_sends(pouch_full_line)
      allow(DRC).to receive(:bput).and_return(fill_reply)
      expect(described_class).not_to receive(:swap_out_full_gempouch?)

      described_class.fill_gem_pouch_with_container('soft gem', 'pouch', 'cloth lootsack')

      expect(Flags['pouch-full']).to be_a(MatchData)
      expect(Flags['pouch-full'].string).to eq(pouch_full_line)
    end

    it 'swaps its pouch on a full line during the fill and the other script sees that line too' do
      Flags.add('pouch-full', other_scripts_pattern)
      fills = 0
      allow(DRC).to receive(:bput) do
        fills += 1
        game_sends(pouch_full_line) if fills == 1
        fill_reply
      end
      expect(described_class).to receive(:swap_out_full_gempouch?)
        .with('soft gem', 'pouch', nil, 'backpack', false).once.and_return(true)

      described_class.fill_gem_pouch_with_container('soft gem', 'pouch', 'cloth lootsack', nil, 'backpack')

      expect(Flags['pouch-full']).to be_a(MatchData)
      expect(Flags.matchers['pouch-full']).to eq([other_scripts_pattern])
    end

    # Two scripts can fill at once (a hunting script's autoloot fill and a
    # manual fill, say). The call that finishes first must not remove the
    # other call's flag, or the other call misses its pouch filling up.
    it 'still swaps on a full line after an overlapping call has returned' do
      caller_a_fills = 0
      allow(DRC).to receive(:bput) do
        caller_a_fills += 1
        if caller_a_fills == 1
          # Caller B runs a whole fill while caller A's first FILL is in flight.
          described_class.fill_gem_pouch_with_container('soft gem', 'pouch', 'cloth lootsack')
          game_sends(pouch_full_line)
        end
        fill_reply
      end
      expect(described_class).to receive(:swap_out_full_gempouch?)
        .with('soft gem', 'pouch', nil, 'backpack', false).once.and_return(true)

      described_class.fill_gem_pouch_with_container('soft gem', 'pouch', 'cloth lootsack', nil, 'backpack')

      expect(Flags.matchers.keys).to be_empty
    end

    it 'removes its own flag when it returns' do
      allow(DRC).to receive(:bput).and_return(fill_reply)

      described_class.fill_gem_pouch_with_container('soft gem', 'pouch', 'cloth lootsack')

      expect(Flags.matchers.keys).to be_empty
    end
  end

  describe '#count_item_parts' do
    before do
      allow(described_class).to receive(:waitrt?)
    end

    context 'when item not found' do
      it 'returns 0 when item not found' do
        stub_bput('I could not find what you were referring to.')
        expect(described_class.count_item_parts('ingot')).to eq(0)
      end
    end

    context 'when item is non-stackable' do
      it 'logs message and counts items instead' do
        allow(DRC).to receive(:bput).and_return('tell you much of anything.')
        allow(described_class).to receive(:count_items).and_return(3)
        expect(Lich::Messaging).to receive(:msg).with('bold', /non-stackable item/)
        expect(described_class.count_item_parts('sword')).to eq(3)
      end
    end

    context 'when counting parts with text number' do
      it 'returns the count using text2num' do
        allow(DRC).to receive(:bput).and_return('There are five parts left.', 'I could not find what you were referring to.')
        allow(DRC).to receive(:text2num).with('five').and_return(5)
        expect(described_class.count_item_parts('ingot')).to eq(5)
      end
    end

    context 'with numeric count' do
      it 'parses numeric value' do
        allow(DRC).to receive(:bput).and_return('There are 10 parts left.', 'I could not find what you were referring to.')
        expect(described_class.count_item_parts('ingot')).to eq(10)
      end
    end

    context 'with multiple ordinals' do
      it 'counts across multiple stacks' do
        allow(DRC).to receive(:bput).and_return(
          'There are 5 parts left.',
          'There are 3 parts left.',
          'I could not find what you were referring to.'
        )
        expect(described_class.count_item_parts('ingot')).to eq(8)
      end
    end
  end

  describe '#count_items_in_container' do
    it 'counts matching items in container' do
      stub_bput('You rummage through your pouch and see a gem, a gem, and a rock.')
      expect(described_class.count_items_in_container('gem', 'pouch')).to eq(2)
    end

    it 'returns 0 when no matching items' do
      stub_bput('You rummage through your pouch and see a rock.')
      expect(described_class.count_items_in_container('gem', 'pouch')).to eq(0)
    end

    it 'returns 0 when container is empty' do
      stub_bput('That would accomplish nothing.')
      expect(described_class.count_items_in_container('gem', 'pouch')).to eq(0)
    end
  end

  describe '#count_lockpick_container' do
    before { allow(described_class).to receive(:waitrt?) }

    it 'returns capacity when container has space' do
      stub_bput('it might hold an additional 15 lockpicks.')
      expect(described_class.count_lockpick_container('ring')).to eq(15)
    end

    it 'returns 0 when container is full' do
      stub_bput('it appears to be full.')
      expect(described_class.count_lockpick_container('ring')).to eq(0)
    end

    it 'returns count when empty' do
      stub_bput('25 lockpicks would probably fit.')
      expect(described_class.count_lockpick_container('ring')).to eq(25)
    end
  end

  describe '#count_necro_stacker' do
    it 'returns the item count' do
      stub_bput('The stacker currently holds 42 items.')
      expect(described_class.count_necro_stacker('stacker')).to eq(42)
    end

    it 'returns 0 when no match' do
      stub_bput('You see nothing special.')
      expect(described_class.count_necro_stacker('stacker')).to eq(0)
    end
  end

  describe '#count_all_boxes' do
    let(:settings) do
      OpenStruct.new(
        picking_box_source: 'pack',
        pick: {
          'picking_box_sources' => ['bag'],
          'blacklist_container' => 'sack',
          'too_hard_container'  => nil
        }
      )
    end

    it 'counts boxes across all configured containers' do
      allow(described_class).to receive(:get_box_list_in_container).and_return(['box1'], ['box2', 'box3'], [])
      expect(described_class.count_all_boxes(settings)).to eq(3)
    end

    it 'handles empty containers' do
      allow(described_class).to receive(:get_box_list_in_container).and_return([])
      expect(described_class.count_all_boxes(settings)).to eq(0)
    end
  end

  describe '#get_box_list_in_container' do
    it 'delegates to DRC.rummage' do
      expect(DRC).to receive(:rummage).with('B', 'pack').and_return(['box1', 'box2'])
      expect(described_class.get_box_list_in_container('pack')).to eq(['box1', 'box2'])
    end
  end

  describe '#get_scroll_list_in_container' do
    it 'delegates to DRC.rummage' do
      expect(DRC).to receive(:rummage).with('SC', 'pack').and_return(['scroll1'])
      expect(described_class.get_scroll_list_in_container('pack')).to eq(['scroll1'])
    end
  end

  describe '#get_inventory_by_type' do
    def stub_issue_command(lines)
      allow(Lich::Util).to receive(:issue_command).and_return(lines)
    end

    context 'when type is valid' do
      it 'returns list of items with articles stripped' do
        stub_issue_command([
                             'All of your worn combat equipment:',
                             '  a steel plate helm',
                             '  some iron gauntlets',
                             '  a dark leather jerkin with reinforced seams'
                           ])
        result = described_class.get_inventory_by_type('combat')
        expect(result).to eq(['steel plate helm', 'iron gauntlets', 'dark leather jerkin with reinforced seams'])
      end

      it 'strips (closed) suffix from containers' do
        stub_issue_command([
                             'All of your container items:',
                             '  a leather backpack (closed)'
                           ])
        result = described_class.get_inventory_by_type('container')
        expect(result).to include('leather backpack')
      end

      it 'handles empty inventory' do
        stub_issue_command(["You aren't wearing anything like that."])
        result = described_class.get_inventory_by_type('combat')
        expect(result).to eq([])
      end

      it 'excludes items at feet' do
        stub_issue_command([
                             'All of your worn combat equipment:',
                             '  a steel plate helm',
                             'Lying at your feet you see:',
                             '  a dropped sword'
                           ])
        result = described_class.get_inventory_by_type('combat')
        expect(result).to eq(['steel plate helm'])
      end
    end

    context 'when type is invalid' do
      it 'returns empty array and logs message' do
        stub_issue_command(nil)
        expect(Lich::Messaging).to receive(:msg).with('bold', /No inventory data/)
        expect(described_class.get_inventory_by_type('invalid')).to eq([])
      end
    end

    it 'uses issue_command with correct start/end patterns' do
      expect(Lich::Util).to receive(:issue_command).with(
        'inventory combat',
        /^All of your |^You aren't wearing anything like that|^Both of your hands are empty/,
        /^\[Use INVENTORY HELP/,
        hash_including(timeout: 5, usexml: false, include_end: false)
      ).and_return([])
      described_class.get_inventory_by_type('combat')
    end
  end

  describe '#get_item_list' do
    it 'delegates to rummage_container for rummage verb' do
      expect(described_class).to receive(:rummage_container).with('pack').and_return(['sword'])
      expect(described_class.get_item_list('pack', 'rummage')).to eq(['sword'])
    end

    it 'delegates to look_in_container for look verb' do
      expect(described_class).to receive(:look_in_container).with('pack').and_return(['sword'])
      expect(described_class.get_item_list('pack', 'look')).to eq(['sword'])
    end
  end

  describe '#have_item_by_look?' do
    context 'when item is nil' do
      it 'returns false for nil item' do
        expect(described_class.have_item_by_look?(nil, 'pack')).to be false
      end
    end

    context 'when item exists' do
      it 'returns true when item found in container' do
        stub_bput('You see nothing unusual about the sword.')
        expect(described_class.have_item_by_look?('sword', 'pack')).to be true
      end
    end

    context 'when item not found' do
      it 'returns false when item not in container' do
        stub_bput('I could not find what you were referring to.')
        expect(described_class.have_item_by_look?('sword', 'pack')).to be false
      end
    end
  end

  describe '#get_item_from_eddy_portal?' do
    before do
      allow(described_class).to receive(:open_container?).and_return(true)
      allow(described_class).to receive(:look_in_container).and_return(['item'])
    end

    context 'when eddy cannot be opened' do
      it 'returns false when portal fails to open' do
        allow(described_class).to receive(:open_container?).and_return(false)
        expect(described_class.get_item_from_eddy_portal?('gem', 'portal')).to be false
      end
    end

    context 'when get succeeds' do
      it 'returns true when item retrieved from portal' do
        stub_bput('You get a gem from the portal.')
        expect(described_class.get_item_from_eddy_portal?('gem', 'portal')).to be true
      end
    end

    context 'when get fails' do
      it 'returns false when item not in portal' do
        stub_bput('Get what?')
        expect(described_class.get_item_from_eddy_portal?('gem', 'portal')).to be false
      end
    end
  end

  describe '#get_item_safe' do
    it 'delegates to get_item_safe?' do
      expect(described_class).to receive(:get_item_safe?).with('sword', 'pack').and_return(true)
      expect(described_class.get_item_safe('sword', 'pack')).to be true
    end
  end

  describe '#put_away_item_safe?' do
    it 'adds my prefix and delegates to put_away_item_unsafe?' do
      expect(described_class).to receive(:put_away_item_unsafe?).with('my sword', 'my pack').and_return(true)
      described_class.put_away_item_safe?('sword', 'pack')
    end
  end

  describe '#wear_item_safe?' do
    it 'adds my prefix and delegates to wear_item_unsafe?' do
      expect(described_class).to receive(:wear_item_unsafe?).with('my cloak').and_return(true)
      described_class.wear_item_safe?('cloak')
    end
  end

  describe '#remove_item_safe?' do
    it 'adds my prefix and delegates to remove_item_unsafe?' do
      expect(described_class).to receive(:remove_item_unsafe?).with('my cloak').and_return(true)
      described_class.remove_item_safe?('cloak')
    end
  end

  describe '#stow_item_safe?' do
    it 'adds my prefix and delegates to stow_item_unsafe?' do
      expect(described_class).to receive(:stow_item_unsafe?).with('my sword').and_return(true)
      described_class.stow_item_safe?('sword')
    end
  end

  #########################################
  # GEM POUCH HANDLING - NEW TESTS
  #########################################

  describe 'gem pouch constants' do
    describe 'FILL_POUCH_SUCCESS_PATTERNS' do
      it 'is a frozen constant' do
        expect(described_class::FILL_POUCH_SUCCESS_PATTERNS).to be_frozen
      end

      it 'contains expected patterns' do
        patterns = described_class::FILL_POUCH_SUCCESS_PATTERNS
        expect(patterns.any? { |p| 'You open your pouch'.match?(p) }).to be true
        expect(patterns.any? { |p| 'You fill your pouch with gems'.match?(p) }).to be true
        expect(patterns.any? { |p| "There aren't any gems".match?(p) }).to be true
      end
    end

    describe 'FILL_POUCH_NEEDS_TIE_PATTERNS' do
      it 'is a frozen constant' do
        expect(described_class::FILL_POUCH_NEEDS_TIE_PATTERNS).to be_frozen
      end

      it 'contains expected patterns' do
        patterns = described_class::FILL_POUCH_NEEDS_TIE_PATTERNS
        expect(patterns.any? { |p| "You'd better tie it up before putting".match?(p) }).to be true
        expect(patterns.any? { |p| "You'll need to tie it up before".match?(p) }).to be true
      end

      # Game lines from 2026-12 logs; each is one line.
      it 'matches the "too valuable to leave untied" line, where "You\'ll need" is mid-line' do
        patterns = described_class::FILL_POUCH_NEEDS_TIE_PATTERNS
        line = "The soft gem pouch is too valuable to leave untied.  You'll need to tie it up before putting more gems inside."
        expect(patterns.any? { |p| line.match?(p) }).to be true
      end

      it 'matches the "wealth of gems" line (the game sends it to STOW; FILL takes it too)' do
        patterns = described_class::FILL_POUCH_NEEDS_TIE_PATTERNS
        line = "You've already got a wealth of gems in there!  You'd better tie it up before putting more gems inside."
        expect(patterns.any? { |p| line.match?(p) }).to be true
      end

      it 'matches the text bput returns for the "too valuable" line (the case statement re-matches it)' do
        patterns = described_class::FILL_POUCH_NEEDS_TIE_PATTERNS
        line = "The black gem pouch is too valuable to leave untied.  You'll need to tie it up before putting more gems inside."
        returned = patterns.lazy.map { |p| line.match(p) }.find(&:itself).to_a.first
        expect(returned).to start_with('The black gem pouch is too valuable')
        expect(patterns.any? { |p| returned.match?(p) }).to be true
      end

      it 'does not match the words quoted in speech' do
        patterns = described_class::FILL_POUCH_NEEDS_TIE_PATTERNS
        [
          %(Someone says, "You'll need to tie it up before putting more gems inside."),
          %(Someone says, "The pouch is too valuable to leave untied.  You'll need to tie it up before."),
          %(You say, "You'd better tie it up before putting more gems inside."),
          %(The guard says, "The pouch is too valuable to leave untied.  You'll need to tie it up before putting more gems inside.")
        ].each do |line|
          expect(patterns.none? { |p| line.match?(p) }).to be(true), line
        end
      end
    end

    describe 'FILL_POUCH_FULL_PATTERN' do
      it 'is a frozen constant' do
        expect(described_class::FILL_POUCH_FULL_PATTERN).to be_frozen
      end

      it 'matches full pouch message' do
        expect('is too full to fit any more').to match(described_class::FILL_POUCH_FULL_PATTERN)
      end
    end

    describe 'FILL_POUCH_FAILURE_PATTERNS' do
      it 'is a frozen constant' do
        expect(described_class::FILL_POUCH_FAILURE_PATTERNS).to be_frozen
      end

      it 'contains expected patterns' do
        patterns = described_class::FILL_POUCH_FAILURE_PATTERNS
        expect(patterns.any? { |p| 'Please rephrase that command'.match?(p) }).to be true
        expect(patterns.any? { |p| 'What were you referring to'.match?(p) }).to be true
      end

      it 'does not contain empty source pattern (moved to success)' do
        patterns = described_class::FILL_POUCH_FAILURE_PATTERNS
        expect(patterns.any? { |p| "There aren't any gems".match?(p) }).to be false
      end
    end

    describe 'INV_BELT_START_PATTERN' do
      it 'is a frozen constant' do
        expect(described_class::INV_BELT_START_PATTERN).to be_frozen
      end

      it 'matches belt inventory header' do
        expect('All of your items worn attached to the belt:').to match(described_class::INV_BELT_START_PATTERN)
      end
    end

    describe 'INV_BELT_END_PATTERN' do
      it 'is a frozen constant' do
        expect(described_class::INV_BELT_END_PATTERN).to be_frozen
      end

      it 'matches inventory help footer' do
        expect('[Use INVENTORY HELP for more options.]').to match(described_class::INV_BELT_END_PATTERN)
      end
    end

    describe 'TIE_ITEM_SUCCESS_PATTERNS' do
      it 'includes already tied pattern' do
        patterns = described_class::TIE_ITEM_SUCCESS_PATTERNS
        expect(patterns.any? { |p| 'has already been tied off'.match?(p) }).to be true
        expect(patterns).to include(described_class::TIE_ITEM_ALREADY_TIED_PATTERN)
      end

      it 'does not count the empty-pouch reply as a successful tie' do
        patterns = described_class::TIE_ITEM_SUCCESS_PATTERNS
        expect(patterns.any? { |p| "Tie it off when it's empty?  Why?".match?(p) }).to be false
        expect("Tie it off when it's empty?  Why?").to match(described_class::TIE_ITEM_EMPTY_PATTERN)
      end

      # Real TIE success replies (game logs, plus the "You carefully tie" form
      # other scripts wait for).
      [
        'You tie up the soft gem pouch.',
        'You attach a loimic slender awl to a strap on your tailor\'s toolbelt.',
        'You attach a soft gem pouch to your belt.',
        'You carefully tie your rope to your belt.',
        'You carefully tie your knobby stick and rock together.',
        'The soft gem pouch has already been tied off.'
      ].each do |reply|
        it "matches the real reply #{reply.inspect}" do
          expect(described_class::TIE_ITEM_SUCCESS_PATTERNS.any? { |p| reply.match?(p) }).to be true
        end
      end

      # Lines from real logs that can arrive while a TIE waits for its reply
      # (combat, spell wear-off, other scripts' commands). bput returns the
      # first line any pattern matches, so none of these may match.
      [
        'You must be closer to use tactical abilities on your opponent.',
        "You feel the divinity seep from your bones as the previous blessing of Urrem'tier wanes.",
        'You untie a steel carving knife from the straps of your cotton odaj.',
        'You untie your skates and slip them off of your feet.',
        'You slide your ice skates on your feet and tightly tie the laces.',
        'You get a darkstone foil tied with an ornamental winterweave sword knot from inside your kirmiko pocket.',
        'You catch sight of a parchment detailing the facilities and a series of disclaimers.',
        'You get a firestained agonite bola with braided onyx-hide ties from inside your kirmiko pocket.'
      ].each do |line|
        it "does not match the unrelated line #{line.inspect}" do
          expect(described_class::TIE_ITEM_SUCCESS_PATTERNS.select { |p| line.match?(p) }).to be_empty
        end
      end
    end
  end

  describe '#check_belt_for_pouch?' do
    let(:adj) { 'soft' }
    let(:noun) { 'pouch' }

    context 'when issue_command returns nil (timeout)' do
      it 'returns false on timeout' do
        allow(Lich::Util).to receive(:issue_command).and_return(nil)
        expect(described_class.check_belt_for_pouch?(adj, noun)).to be false
      end
    end

    context 'when issue_command returns empty array' do
      it 'returns false when belt is empty' do
        allow(Lich::Util).to receive(:issue_command).and_return([])
        expect(described_class.check_belt_for_pouch?(adj, noun)).to be false
      end
    end

    context 'when matching gem pouch found on belt' do
      it 'returns true when pouch found on belt' do
        belt_contents = [
          'All of your items worn attached to the belt:',
          '  a soft gem pouch (closed)',
          '  a leather wallet',
          '  a lockpick ring'
        ]
        allow(Lich::Util).to receive(:issue_command).and_return(belt_contents)
        expect(described_class.check_belt_for_pouch?(adj, noun)).to be true
      end
    end

    context 'when no matching gem pouch found' do
      it 'returns false when no matching pouch' do
        belt_contents = [
          'All of your items worn attached to the belt:',
          '  a leather wallet',
          '  a lockpick ring'
        ]
        allow(Lich::Util).to receive(:issue_command).and_return(belt_contents)
        expect(described_class.check_belt_for_pouch?(adj, noun)).to be false
      end
    end

    context 'when non-gem pouch found' do
      it 'returns false (requires gem in name)' do
        belt_contents = [
          'All of your items worn attached to the belt:',
          '  a soft leather pouch',
          '  a lockpick ring'
        ]
        allow(Lich::Util).to receive(:issue_command).and_return(belt_contents)
        expect(described_class.check_belt_for_pouch?(adj, noun)).to be false
      end
    end

    context 'with different adjective' do
      it 'matches the configured adjective' do
        belt_contents = [
          'All of your items worn attached to the belt:',
          '  a large gem pouch (closed)',
          '  a soft gem pouch (closed)'
        ]
        allow(Lich::Util).to receive(:issue_command).and_return(belt_contents)
        expect(described_class.check_belt_for_pouch?('large', 'pouch')).to be true
        expect(described_class.check_belt_for_pouch?('fuzzy', 'pouch')).to be false
      end
    end

    it 'calls issue_command with correct parameters' do
      expect(Lich::Util).to receive(:issue_command).with(
        'inv belt',
        described_class::INV_BELT_START_PATTERN,
        described_class::INV_BELT_END_PATTERN,
        timeout: 3,
        silent: true,
        quiet: true,
        usexml: false,
        include_end: false
      ).and_return([])
      described_class.check_belt_for_pouch?(adj, noun)
    end
  end

  describe '#tie_gem_pouch?' do
    let(:adj) { 'soft' }
    let(:noun) { 'pouch' }

    context 'when tie succeeds' do
      it 'returns true when pouch ties' do
        allow(described_class).to receive(:tie_item?).and_return(true)
        expect(described_class.tie_gem_pouch?(adj, noun)).to be true
      end
    end

    context 'when tie fails' do
      it 'returns false when pouch tie fails' do
        allow(described_class).to receive(:tie_item?).and_return(false)
        expect(described_class.tie_gem_pouch?(adj, noun)).to be false
      end
    end

    it 'delegates to tie_item? with combined name' do
      expect(described_class).to receive(:tie_item?).with('soft pouch').and_return(true)
      described_class.tie_gem_pouch?(adj, noun)
    end
  end

  describe '#tie_gem_pouch (deprecated)' do
    let(:adj) { 'soft' }
    let(:noun) { 'pouch' }

    {
      'You tie up the soft pouch.'                => false,
      'The soft pouch has already been tied off.' => false,
      "Tie it off when it's empty?  Why?"         => false,
      'Tie what?'                                 => true,
      ''                                          => true
    }.each do |reply, warns|
      it "#{warns ? 'logs' : 'does not log'} an error for #{reply.empty? ? 'no reply (timeout)' : reply.inspect}" do
        stub_bput(reply)
        if warns
          expect(Lich::Messaging).to receive(:msg).with('bold', /Failed to tie soft pouch/)
        else
          expect(Lich::Messaging).not_to receive(:msg)
        end
        described_class.tie_gem_pouch(adj, noun)
      end
    end

    it 'ties the pouch by adjective and noun' do
      expect(DRC).to receive(:bput).with('tie my soft pouch ', any_args).and_return('You tie up the soft pouch.')
      described_class.tie_gem_pouch(adj, noun)
    end
  end

  describe '#remove_and_stow_pouch? (simplified)' do
    let(:adj) { 'soft' }
    let(:noun) { 'pouch' }

    context 'when remove fails' do
      it 'returns false and logs message' do
        allow(described_class).to receive(:remove_item?).and_return(false)
        expect(Lich::Messaging).to receive(:msg).with('bold', /Unable to remove existing pouch/)
        expect(described_class.remove_and_stow_pouch?(adj, noun)).to be false
      end
    end

    context 'when put_away succeeds' do
      it 'returns true when put away works' do
        allow(described_class).to receive(:remove_item?).and_return(true)
        allow(described_class).to receive(:put_away_item?).and_return(true)
        expect(described_class.remove_and_stow_pouch?(adj, noun, 'container')).to be true
      end

      it 'does not call stow_item?' do
        allow(described_class).to receive(:remove_item?).and_return(true)
        allow(described_class).to receive(:put_away_item?).and_return(true)
        expect(described_class).not_to receive(:stow_item?)
        described_class.remove_and_stow_pouch?(adj, noun, 'container')
      end
    end

    context 'when put_away fails but stow succeeds' do
      it 'returns true via stow fallback' do
        allow(described_class).to receive(:remove_item?).and_return(true)
        allow(described_class).to receive(:put_away_item?).and_return(false)
        allow(described_class).to receive(:stow_item?).and_return(true)
        expect(described_class.remove_and_stow_pouch?(adj, noun, 'container')).to be true
      end
    end

    context 'when both put_away and stow fail' do
      it 'returns false when all storage fails' do
        allow(described_class).to receive(:remove_item?).and_return(true)
        allow(described_class).to receive(:put_away_item?).and_return(false)
        allow(described_class).to receive(:stow_item?).and_return(false)
        expect(described_class.remove_and_stow_pouch?(adj, noun, 'container')).to be false
      end
    end
  end

  describe '#swap_out_full_gempouch? (with belt check)' do
    let(:adj) { 'soft' }
    let(:noun) { 'pouch' }

    before do
      allow(DRC).to receive(:left_hand).and_return(nil)
      allow(DRC).to receive(:right_hand).and_return(nil)
      allow(described_class).to receive(:remove_and_stow_pouch?).and_return(true)
    end

    context 'when no free hand' do
      it 'returns false and logs message' do
        allow(DRC).to receive(:left_hand).and_return('sword')
        allow(DRC).to receive(:right_hand).and_return('shield')
        expect(Lich::Messaging).to receive(:msg).with('bold', /No free hand/)
        expect(described_class.swap_out_full_gempouch?(adj, noun)).to be false
      end
    end

    context 'when remove_and_stow fails' do
      it 'returns false and logs message' do
        allow(described_class).to receive(:remove_and_stow_pouch?).and_return(false)
        expect(Lich::Messaging).to receive(:msg).with('bold', /Remove and stow pouch routine failed/)
        expect(described_class.swap_out_full_gempouch?(adj, noun)).to be false
      end
    end

    context 'when pouch found on belt' do
      before do
        allow(described_class).to receive(:check_belt_for_pouch?).and_return(true)
      end

      it 'logs informational message about using belt pouch' do
        allow(described_class).to receive(:untie_item?).and_return(true)
        allow(described_class).to receive(:wear_item?).and_return(true)
        expect(Lich::Messaging).to receive(:msg).with('plain', /Found existing.*on belt/)
        described_class.swap_out_full_gempouch?(adj, noun, nil, 'spare_container')
      end

      it 'unties the belt pouch' do
        allow(described_class).to receive(:wear_item?).and_return(true)
        expect(described_class).to receive(:untie_item?).with("#{adj} #{noun}").and_return(true)
        described_class.swap_out_full_gempouch?(adj, noun, nil, 'spare_container')
      end

      context 'when untie fails' do
        it 'returns false and logs message' do
          allow(described_class).to receive(:untie_item?).and_return(false)
          # First logs plain "Found existing..." then bold "Could not untie..."
          allow(Lich::Messaging).to receive(:msg).with('plain', /Found existing/)
          expect(Lich::Messaging).to receive(:msg).with('bold', /Could not untie existing pouch/)
          expect(described_class.swap_out_full_gempouch?(adj, noun, nil, 'spare_container')).to be false
        end
      end

      it 'does not call get_item?' do
        allow(described_class).to receive(:untie_item?).and_return(true)
        allow(described_class).to receive(:wear_item?).and_return(true)
        expect(described_class).not_to receive(:get_item?)
        described_class.swap_out_full_gempouch?(adj, noun, nil, 'spare_container')
      end
    end

    context 'when no pouch on belt' do
      before do
        allow(described_class).to receive(:check_belt_for_pouch?).and_return(false)
      end

      it 'gets pouch from spare container' do
        allow(described_class).to receive(:wear_item?).and_return(true)
        expect(described_class).to receive(:get_item?).with("#{adj} #{noun}", 'spare_container').and_return(true)
        described_class.swap_out_full_gempouch?(adj, noun, nil, 'spare_container')
      end

      context 'when get_item fails' do
        it 'returns false and logs message' do
          allow(described_class).to receive(:get_item?).and_return(false)
          expect(Lich::Messaging).to receive(:msg).with('bold', /No spare pouch found/)
          expect(described_class.swap_out_full_gempouch?(adj, noun, nil, 'spare_container')).to be false
        end
      end
    end

    context 'when wear fails' do
      it 'returns false and logs message' do
        allow(described_class).to receive(:check_belt_for_pouch?).and_return(false)
        allow(described_class).to receive(:get_item?).and_return(true)
        allow(described_class).to receive(:wear_item?).and_return(false)
        expect(Lich::Messaging).to receive(:msg).with('bold', /Could not wear new pouch/)
        expect(described_class.swap_out_full_gempouch?(adj, noun, nil, 'spare_container')).to be false
      end
    end

    context 'when should_tie_gem_pouches is true' do
      before do
        allow(described_class).to receive(:check_belt_for_pouch?).and_return(false)
        allow(described_class).to receive(:get_item?).and_return(true)
        allow(described_class).to receive(:wear_item?).and_return(true)
      end

      context 'when tie succeeds' do
        it 'returns true after tying new pouch' do
          allow(described_class).to receive(:tie_item_result).and_return(:tied)
          expect(described_class.swap_out_full_gempouch?(adj, noun, nil, 'spare', true)).to be true
        end
      end

      context 'when tie fails' do
        it 'logs warning but still returns true (pouch is worn)' do
          allow(described_class).to receive(:tie_item_result).and_return(:failed)
          expect(Lich::Messaging).to receive(:msg).with('bold', /Could not tie new pouch/)
          expect(described_class.swap_out_full_gempouch?(adj, noun, nil, 'spare', true)).to be true
        end
      end
    end

    context 'when should_tie_gem_pouches is false' do
      it 'does not try to tie the new pouch' do
        allow(described_class).to receive(:check_belt_for_pouch?).and_return(false)
        allow(described_class).to receive(:get_item?).and_return(true)
        allow(described_class).to receive(:wear_item?).and_return(true)
        expect(described_class).not_to receive(:tie_item_result)
        described_class.swap_out_full_gempouch?(adj, noun, nil, 'spare', false)
      end
    end
  end

  describe '#fill_gem_pouch_with_container (with constants and proper returns)' do
    let(:adj) { 'soft' }
    let(:noun) { 'pouch' }
    let(:source) { 'sack' }

    before do
      allow(Flags).to receive(:add)
      allow(Flags).to receive(:delete)
      allow(Flags).to receive(:reset)
      allow(Flags).to receive(:[]).and_return(false)
    end

    it 'adds flag with FILL_POUCH_FULL_PATTERN constant' do
      stub_bput('You fill your pouch.')
      expect(Flags).to receive(:add).with(a_string_starting_with("#{described_class::FILL_POUCH_FULL_FLAG_PREFIX}-"), described_class::FILL_POUCH_FULL_PATTERN)
      described_class.fill_gem_pouch_with_container(adj, noun, source)
    end

    it 'always deletes flag in ensure block' do
      allow(DRC).to receive(:bput).and_raise(StandardError)
      expect(Flags).to receive(:delete).with(a_string_starting_with("#{described_class::FILL_POUCH_FULL_FLAG_PREFIX}-"))
      expect { described_class.fill_gem_pouch_with_container(adj, noun, source) }.to raise_error(StandardError)
    end

    context 'when container not found' do
      it 'logs message and returns early' do
        stub_bput('Please rephrase that command')
        expect(Lich::Messaging).to receive(:msg).with('bold', /Fill failed/)
        described_class.fill_gem_pouch_with_container(adj, noun, source)
      end
    end

    context 'when no gems in container' do
      it 'completes successfully (empty source is valid)' do
        stub_bput("There aren't any gems")
        expect(Lich::Messaging).not_to receive(:msg).with('bold', /Fill failed/)
        described_class.fill_gem_pouch_with_container(adj, noun, source)
      end
    end

    context 'when pouch needs to be tied (should_tie_gem_pouches=true)' do
      it 'ties pouch and recursively retries' do
        # First call returns needs tie, second call succeeds
        # tie_gem_pouch? called twice: once when needs tie, once after successful fill
        call_count = 0
        allow(DRC).to receive(:bput) do
          call_count += 1
          call_count == 1 ? "You'd better tie it up before putting" : 'You fill your pouch.'
        end
        expect(described_class).to receive(:tie_gem_pouch?).with(adj, noun).at_least(:once).and_return(true)
        described_class.fill_gem_pouch_with_container(adj, noun, source, nil, nil, true)
      end
    end

    context 'when pouch needs to be tied (should_tie_gem_pouches=false)' do
      it 'swaps out the pouch instead' do
        call_count = 0
        allow(DRC).to receive(:bput) do
          call_count += 1
          call_count == 1 ? "You'd better tie it up before putting" : 'You fill your pouch.'
        end
        expect(described_class).to receive(:swap_out_full_gempouch?).and_return(true)
        described_class.fill_gem_pouch_with_container(adj, noun, source, nil, 'spare', false)
      end

      it 'logs and returns if swap fails' do
        stub_bput("You'd better tie it up before putting")
        allow(described_class).to receive(:swap_out_full_gempouch?).and_return(false)
        expect(Lich::Messaging).to receive(:msg).with('bold', /Could not swap gem pouches/)
        described_class.fill_gem_pouch_with_container(adj, noun, source, nil, 'spare', false)
      end
    end

    context 'when pouch is full (direct match)' do
      it 'swaps out the pouch and recursively retries' do
        call_count = 0
        allow(DRC).to receive(:bput) do
          call_count += 1
          call_count == 1 ? 'is too full to fit' : 'You fill your pouch.'
        end
        expect(described_class).to receive(:swap_out_full_gempouch?).and_return(true)
        described_class.fill_gem_pouch_with_container(adj, noun, source, nil, 'spare', false)
      end
    end

    context 'when pouch fills up mid-operation (flag set)' do
      it 'resets flag, swaps pouch, and retries' do
        # First call succeeds but flag is set, second call succeeds
        call_count = 0
        allow(DRC).to receive(:bput) do
          call_count += 1
          'You fill your pouch.'
        end
        allow(Flags).to receive(:[]).with(a_string_starting_with("#{described_class::FILL_POUCH_FULL_FLAG_PREFIX}-")).and_return(true, false)
        expect(Flags).to receive(:reset).with(a_string_starting_with("#{described_class::FILL_POUCH_FULL_FLAG_PREFIX}-"))
        expect(described_class).to receive(:swap_out_full_gempouch?).and_return(true)
        described_class.fill_gem_pouch_with_container(adj, noun, source, nil, 'spare', false)
      end
    end

    context 'when fill succeeds' do
      before { stub_bput('You fill your pouch.') }

      it 'ties pouch if should_tie_gem_pouches is true' do
        expect(described_class).to receive(:tie_gem_pouch?).with(adj, noun)
        described_class.fill_gem_pouch_with_container(adj, noun, source, nil, nil, true)
      end

      it 'does not tie pouch if should_tie_gem_pouches is false' do
        expect(described_class).not_to receive(:tie_gem_pouch?)
        described_class.fill_gem_pouch_with_container(adj, noun, source, nil, nil, false)
      end
    end
  end

  #########################################
  # SHEATH/WIELD/SWAP/UNLOAD PATTERN SPECS
  #########################################

  describe 'SHEATH_ITEM_SUCCESS_PATTERNS' do
    subject(:patterns) { described_class::SHEATH_ITEM_SUCCESS_PATTERNS }

    [
      'Sheathing your sword, you put it away.',
      'You sheath your sword in your scabbard.',
      'You secure your dagger.',
      'You slip the knife into your thigh sheath.',
      'You hang the axe on your harness.',
      'You strap a longsword to your back.',
      'You easily strap the blade to your harness.',
      'With a flick of your wrist you stealthily sheath your weapon.',
      'With a flick of your wrist, you stealthily sheath your weapon.',
      'With fluid and stealthy movements you slip the sabre into your harness.',
      'The longsword slides easily into the scabbard.'
    ].each do |message|
      it "matches '#{message}'" do
        expect(patterns.any? { |p| p.match?(message) }).to be true
      end
    end

    it 'is splatted into PUT_AWAY_ITEM_SUCCESS_PATTERNS' do
      patterns.each do |pattern|
        expect(described_class::PUT_AWAY_ITEM_SUCCESS_PATTERNS).to include(pattern)
      end
    end
  end

  describe 'SHEATH_ITEM_FAILURE_PATTERNS' do
    subject(:patterns) { described_class::SHEATH_ITEM_FAILURE_PATTERNS }

    [
      'Sheath your sword where?',
      "There's no room for that.",
      'The scabbard is too small to hold that.',
      'The sheath is too wide to fit in.',
      'Your right hand is too injured to do that.',
      'Your left hand is too injured to do that.'
    ].each do |message|
      it "matches '#{message}'" do
        expect(patterns.any? { |p| p.match?(message) }).to be true
      end
    end
  end

  describe 'WIELD_ITEM_SUCCESS_PATTERNS' do
    subject(:patterns) { described_class::WIELD_ITEM_SUCCESS_PATTERNS }

    [
      'You draw your sword from your scabbard.',
      'You deftly remove a dagger from your thigh sheath.',
      'You slip a knife from its hiding place.',
      'With a flick of your wrist you stealthily unsheath your weapon.',
      'With a flick of your wrist, you stealthily unsheath your weapon.',
      'With fluid and stealthy movements you draw the sabre from its harness.',
      'The longsword slides easily out of the scabbard.'
    ].each do |message|
      it "matches '#{message}'" do
        expect(patterns.any? { |p| p.match?(message) }).to be true
      end
    end

    it 'does not match healing draw' do
      expect(patterns.any? { |p| p.match?("You draw Mahtra's wounds closed.") }).to be false
    end
  end

  describe 'WIELD_ITEM_FAILURE_PATTERNS' do
    subject(:patterns) { described_class::WIELD_ITEM_FAILURE_PATTERNS }

    [
      'Wield what?',
      'Your right hand is too injured to do that.',
      'Your left hand is too injured to do that.'
    ].each do |message|
      it "matches '#{message}'" do
        expect(patterns.any? { |p| p.match?(message) }).to be true
      end
    end
  end

  describe 'SWAP_HANDS_SUCCESS_PATTERNS' do
    subject(:patterns) { described_class::SWAP_HANDS_SUCCESS_PATTERNS }

    it "matches 'You move a steel sword to your left hand.'" do
      expect(patterns.any? { |p| p.match?('You move a steel sword to your left hand.') }).to be true
    end
  end

  describe 'SWAP_HANDS_FAILURE_PATTERNS' do
    subject(:patterns) { described_class::SWAP_HANDS_FAILURE_PATTERNS }

    it "matches paralysis message" do
      expect(patterns.any? { |p| p.match?('Will alone cannot conquer the paralysis that has wracked your body.') }).to be true
    end
  end

  describe 'UNLOAD_WEAPON_SUCCESS_PATTERNS' do
    subject(:patterns) { described_class::UNLOAD_WEAPON_SUCCESS_PATTERNS }

    [
      'You unload the crossbow.',
      "<dialogData id='AimTimerDialog'><timer id='firingTimer' value='0' /> </dialogData>You unload the shortbow.",
      "<dialogData id='AimTimerDialog'><timer id='firingTimer' value='0' /> </dialogData>You remain concealed by your surroundings, convinced that your unloading of the crossbow went unobserved.",
      'Your bolt falls from your crossbow to your feet.',
      'As you release the string, the arrow tumbles to the ground.',
      'You remain concealed by your surroundings, convinced that your unloading of the crossbow went unobserved.'
    ].each do |message|
      it "matches '#{message}'" do
        expect(patterns.any? { |p| p.match?(message) }).to be true
      end
    end
  end

  describe 'UNLOAD_WEAPON_FAILURE_PATTERNS' do
    subject(:patterns) { described_class::UNLOAD_WEAPON_FAILURE_PATTERNS }

    [
      "But your crossbow isn't loaded.",
      "You can't unload such a weapon.",
      "You don't have a ranged weapon to unload.",
      'You must be holding the weapon to do that.'
    ].each do |message|
      it "matches '#{message}'" do
        expect(patterns.any? { |p| p.match?(message) }).to be true
      end
    end
  end

  describe '#give_item? swap branch' do
    context "when game says 'You don't need to specify the object' and item is in left hand" do
      it 'retries after successful swap' do
        allow(DRC).to receive(:right_hand).and_return('')
        allow(DRC).to receive(:left_hand).and_return('sword')
        call_count = 0
        allow(DRC).to receive(:bput) do |cmd, *_args|
          call_count += 1
          if cmd.start_with?('give')
            call_count == 1 ? "You don't need to specify the object" : 'has accepted your offer'
          else
            'You move a steel sword to your right hand.'
          end
        end
        expect(described_class.give_item?('Ragge', 'sword')).to be true
      end

      it 'returns false when swap fails (paralysis)' do
        allow(DRC).to receive(:right_hand).and_return('')
        allow(DRC).to receive(:left_hand).and_return('sword')
        call_count = 0
        allow(DRC).to receive(:bput) do |cmd, *_args|
          call_count += 1
          if cmd.start_with?('give')
            "You don't need to specify the object"
          else
            'Will alone cannot conquer the paralysis that has wracked your body.'
          end
        end
        expect(described_class.give_item?('Ragge', 'sword')).to be false
      end
    end
  end

  describe 'PUT_AWAY_ITEM_SUCCESS_PATTERNS anchoring' do
    subject(:patterns) { described_class::PUT_AWAY_ITEM_SUCCESS_PATTERNS }

    it 'does not match fan close message via /^You put/i' do
      # PR #1254 fix: "You'll need to close the fan before you put it away."
      # should NOT match as a success pattern
      message = "You'll need to close the fan before you put it away."
      expect(patterns.any? { |p| p.match?(message) }).to be false
    end

    it 'matches anchored put messages' do
      expect(patterns.any? { |p| p.match?('You put your sword in your scabbard.') }).to be true
    end
  end

  #########################################
  # BOUNDED RECURSION DEPTH LIMIT SPECS
  #########################################

  describe 'bounded recursion depth limits' do
    describe '#stow_hand' do
      it 'returns false when retries exhausted' do
        allow(DRC).to receive(:bput).and_return('Something appears different about')
        expect(Lich::Messaging).to receive(:msg).with('bold', /stow_hand exceeded max retries/)
        expect(described_class.stow_hand('left', retries: 0)).to be false
      end
    end

    describe '#stow_item_unsafe?' do
      it 'returns false when retries exhausted' do
        expect(Lich::Messaging).to receive(:msg).with('bold', /stow_item_unsafe\? exceeded max retries/)
        expect(described_class.stow_item_unsafe?('my sword', retries: 0)).to be false
      end
    end

    describe '#put_away_item_unsafe?' do
      it 'returns false when retries exhausted' do
        expect(Lich::Messaging).to receive(:msg).with('bold', /put_away_item_unsafe\? exceeded max retries/)
        expect(described_class.put_away_item_unsafe?('my sword', 'my backpack', retries: 0)).to be false
      end

      it 'preserves preposition across retries' do
        call_count = 0
        allow(DRC).to receive(:bput) do |command, *_patterns|
          call_count += 1
          if call_count == 1
            expect(command).to eq('put my sword on my saddle')
            'Something appears different about your sword, perhaps try doing that again.'
          else
            expect(command).to eq('put my sword on my saddle')
            'You put your sword on your saddle.'
          end
        end

        expect(described_class.put_away_item_unsafe?('my sword', 'my saddle', 'on', retries: 2)).to be true
        expect(call_count).to eq(2)
      end
    end

    describe '#rummage_container' do
      it 'returns nil when retries exhausted' do
        expect(Lich::Messaging).to receive(:msg).with('bold', /rummage exceeded max retries/)
        expect(described_class.rummage_container('backpack', retries: 0)).to be_nil
      end

      it 'returns empty array for empty container' do
        allow(DRC).to receive(:bput).and_return('There is nothing in there.')
        expect(described_class.rummage_container('backpack')).to eq([])
      end
    end

    describe '#look_in_container' do
      it 'returns nil when retries exhausted' do
        expect(Lich::Messaging).to receive(:msg).with('bold', /look in exceeded max retries/)
        expect(described_class.look_in_container('backpack', retries: 0)).to be_nil
      end

      it 'returns empty array for empty container' do
        allow(DRC).to receive(:bput).and_return('There is nothing in there.')
        expect(described_class.look_in_container('backpack')).to eq([])
      end
    end

    describe '#give_item?' do
      it 'returns false when retries exhausted' do
        expect(Lich::Messaging).to receive(:msg).with('bold', /give_item\? exceeded max retries/)
        expect(described_class.give_item?('Ragge', 'sword', retries: 0)).to be false
      end

      it 'returns false with message when item not in either hand' do
        allow(DRC).to receive(:bput).and_return("You don't need to specify the object")
        allow(DRC).to receive(:right_hand).and_return(nil)
        allow(DRC).to receive(:left_hand).and_return(nil)
        expect(Lich::Messaging).to receive(:msg).with('bold', /could not find .* in either hand/)
        expect(described_class.give_item?('Ragge', 'sword')).to be false
      end
    end

    describe '#in_hand?' do
      it 'returns true (not integer) when item is in left hand' do
        allow(DRC).to receive(:left_hand).and_return('steel sword')
        result = described_class.in_hand?('sword', 'left')
        expect(result).to be true
      end

      it 'returns false (not nil) when item is not in hand' do
        allow(DRC).to receive(:left_hand).and_return(nil)
        result = described_class.in_hand?('sword', 'left')
        expect(result).to be false
      end
    end

    describe '#search?' do
      it 'returns true (not integer) when item is found' do
        allow(DRC).to receive(:bput).and_return('A steel sword is in your backpack.')
        expect(described_class.search?('sword')).to be true
      end

      it 'returns false (not nil) when item is not found' do
        allow(DRC).to receive(:bput).and_return("You can't seem to find anything like that.")
        expect(described_class.search?('sword')).to be false
      end
    end

    describe '#dispose_trash' do
      it 'returns false when retries exhausted' do
        expect(Lich::Messaging).to receive(:msg).with('bold', /dispose_trash exceeded max retries/)
        expect(described_class.dispose_trash('rock', retries: 0)).to be false
      end
    end

    describe '#fill_gem_pouch_with_container' do
      it 'returns when retries exhausted' do
        allow(Flags).to receive(:add)
        allow(Flags).to receive(:delete)
        expect(Lich::Messaging).to receive(:msg).with('bold', /fill_gem_pouch_with_container exceeded max retries/)
        described_class.fill_gem_pouch_with_container('black', 'pouch', 'lootbag', retries: 0)
      end
    end
  end

  # --- DRY helper methods -------------------------------------------

  describe '#execute_dispose_command' do
    before { stub_rock_in_right_hand }

    it 'returns :success when drop succeeds' do
      allow(DRC).to receive(:bput).and_return('You drop a rock.')
      expect(described_class.send(:execute_dispose_command, 'drop my rock', 'rock', 3)).to eq(:success)
    end

    # The item was in hand before the command, so "get my rock" here would
    # take a same-named rock from inventory and trash it.
    it 'never gets the item again when the game says to hold it first' do
      allow(DRC).to receive(:bput).and_return('Perhaps you should be holding that first.')
      allow(DRC).to receive(:right_hand).and_return(nil)
      expect(described_class).not_to receive(:get_item?)
      expect(described_class).not_to receive(:get_item)
      expect(described_class).not_to receive(:dispose_trash)
      expect(described_class.send(:execute_dispose_command, 'put my rock in bin', 'rock', 3)).to be false
    end

    it 'returns :failure, without a get, when the hands still show the item' do
      allow(DRC).to receive(:bput).and_return("But you aren't holding that.")
      expect(described_class).not_to receive(:get_item)
      expect(described_class.send(:execute_dispose_command, 'put my rock in bin', 'rock', 3)).to eq(:failure)
    end

    it 'returns :failure for unrecoverable errors' do
      allow(DRC).to receive(:bput).and_return('What were you referring to?')
      expect(described_class.send(:execute_dispose_command, 'put my rock in bin', 'rock', 3)).to eq(:failure)
    end
  end

  describe '#list_container_contents' do
    it 'returns [] for empty containers' do
      allow(DRC).to receive(:bput).and_return('There is nothing in there.')
      result = described_class.send(:list_container_contents, 'rummage', 'backpack') { |c| c }
      expect(result).to eq([])
    end

    it 'returns nil on failure' do
      allow(DRC).to receive(:bput).and_return('I could not find what you were referring to.')
      expect(Lich::Messaging).to receive(:msg).with('bold', /Unable to rummage/)
      result = described_class.send(:list_container_contents, 'rummage', 'backpack') { |c| c }
      expect(result).to be_nil
    end

    it 'yields the response to the parse block on success' do
      allow(DRC).to receive(:bput).and_return('You rummage through a backpack and see a sword and a shield.')
      result = described_class.send(:list_container_contents, 'rummage', 'backpack') { |contents| [contents] }
      expect(result).to eq(['You rummage through a backpack and see a sword and a shield.'])
    end

    it 'returns nil when retries exhausted' do
      expect(Lich::Messaging).to receive(:msg).with('bold', /rummage exceeded max retries/)
      result = described_class.send(:list_container_contents, 'rummage', 'backpack', retries: 0) { |c| c }
      expect(result).to be_nil
    end
  end

  # dispose_trash runs against a small model of the game: two hands and a
  # backpack. As with put/drop/feed, a dispose command acts only on a held
  # item; when the noun is not held but is in the backpack, the game answers
  # "Perhaps you should be holding that first". The model can lose a reply
  # (the command takes effect but bput times out and returns ''), or remove
  # the held item before a command runs (it decayed or was taken).
  describe '#dispose_trash after a lost or not-holding reply' do
    let(:model_class) do
      Class.new do
        attr_reader :commands, :trashed, :pack, :hands
        attr_accessor :script, :before_command

        def initialize(right: nil, left: nil, pack: [])
          @hands = { 'right' => right, 'left' => left }
          @pack = pack
          @commands = []
          @trashed = []
          @script = {}
          @before_command = {}
          @dispose_count = 0
        end

        def hand_name(hand)
          @hands[hand] && @hands[hand][:name]
        end

        def hand_obj(hand)
          obj = @hands[hand]
          obj ? OpenStruct.new(id: obj[:id], name: obj[:name], noun: obj[:name].split.last) : OpenStruct.new(id: nil, name: 'Empty', noun: nil)
        end

        def held_hand(noun)
          %w[right left].find { |hand| @hands[hand] && @hands[hand][:name].split.last == noun }
        end

        def handle(command)
          @commands << command
          case command
          when /^get my (\S+)/ then handle_get(Regexp.last_match(1))
          when /^(?:put|drop|feed) my (\S+)/ then handle_dispose(command, Regexp.last_match(1))
          # What bput returns for a worn bucket's flush: the first TAP of a
          # pair primes it, the second flushes it (the drum line before each
          # is not waited for).
          when /^tap my / then (@taps = @taps.to_i + 1).odd? ? '[OOC: TAP the bucket again within the next 30 seconds to flush it.].' : 'After a moment, a dull *THUD* echoes from within the bucket.'
          else ''
          end
        end

        def handle_get(noun)
          return 'You are already holding that.' if held_hand(noun)

          item = @pack.find { |obj| obj[:name].split.last == noun }
          free = %w[right left].find { |hand| @hands[hand].nil? }
          return 'What were you referring to?' unless item && free

          @pack.delete(item)
          @hands[free] = item
          "You get #{item[:name]} from inside your backpack."
        end

        def handle_dispose(command, noun)
          index = @dispose_count
          @dispose_count += 1
          @before_command[index]&.call(self)
          mode = @script.fetch(index, :normal)
          return mode.call(self) if mode.respond_to?(:call)

          hand = held_hand(noun)
          unless hand
            return @pack.any? { |obj| obj[:name].split.last == noun } ? 'Perhaps you should be holding that first.' : 'What were you referring to?'
          end
          return mode if mode.is_a?(String)
          return '' if mode == :ignored

          @trashed << @hands[hand]
          @hands[hand] = nil
          return '' if mode == :lost

          command.start_with?('drop') ? "You drop #{noun}." : "You put your #{noun} in the #{command.split.last}."
        end
      end
    end

    let(:model) do
      model_class.new(right: { id: '101', name: 'smooth rock' }, pack: [{ id: '202', name: 'smooth rock' }])
    end

    let(:room_objs) { [] }

    before do
      Lich::Messaging.clear_messages!
      allow(DRC).to receive(:bput) { |command, *_patterns| model.handle(command) }
      allow(DRC).to receive(:left_hand) { model.hand_name('left') }
      allow(DRC).to receive(:right_hand) { model.hand_name('right') }
      allow(DRC).to receive(:get_noun) { |name| name.to_s.split.last }
      allow(GameObj).to receive(:left_hand) { model.hand_obj('left') }
      allow(GameObj).to receive(:right_hand) { model.hand_obj('right') }
      allow(Room).to receive(:current).and_return(OpenStruct.new(tags: []))
      allow(DRRoom).to receive(:room_objs) { room_objs }
      allow(XMLData).to receive(:room_title).and_return('[Town Square]')
      allow(described_class).to receive(:sleep)
    end

    def gets
      model.commands.grep(/^get /)
    end

    def messages
      Lich::Messaging.messages.map { |m| m[:message] }.join("\n")
    end

    context 'when the reply to the first receptacle is lost after the item left the hand' do
      let(:room_objs) { ['waste bin', 'oak barrel'] }

      before { model.script = { 0 => :lost } }

      it 'reports the item disposed without trying another receptacle' do
        expect(described_class.dispose_trash('rock')).to be true
        expect(model.commands).to eq(['put my rock in waste bin'])
      end

      it 'never gets and trashes the same-noun item from the backpack' do
        described_class.dispose_trash('rock')
        expect(gets).to be_empty
        expect(model.pack.map { |obj| obj[:id] }).to eq(['202'])
        expect(model.trashed.map { |obj| obj[:id] }).to eq(['101'])
      end

      it 'says why it treated the unanswered command as done' do
        described_class.dispose_trash('rock')
        expect(messages).to match(/No reply to 'put my rock in waste bin'.*treating it as disposed/)
      end
    end

    context 'when one same-noun item is held in each hand and a reply is lost' do
      let(:room_objs) { ['waste bin', 'oak barrel'] }
      let(:model) do
        model_class.new(right: { id: '101', name: 'smooth rock' }, left: { id: '102', name: 'jagged rock' })
      end

      before { model.script = { 0 => :lost } }

      it 'does not put the other held rock in the next receptacle' do
        expect(described_class.dispose_trash('rock')).to be true
        expect(model.trashed.map { |obj| obj[:id] }).to eq(['101'])
        expect(model.hand_name('left')).to eq('jagged rock')
      end
    end

    context 'when a command goes unanswered and the item is still in hand' do
      let(:room_objs) { ['waste bin', 'oak barrel'] }

      before { model.script = { 0 => :ignored } }

      it 'tries the next receptacle, as before' do
        expect(described_class.dispose_trash('rock')).to be true
        expect(model.commands).to eq(['put my rock in waste bin', 'put my rock in barrel'])
        expect(model.trashed.map { |obj| obj[:id] }).to eq(['101'])
        expect(gets).to be_empty
      end
    end

    context 'when the worn-trashcan put goes unanswered and the item is still in hand' do
      before { model.script = { 0 => :ignored } }

      it 'falls through to the next way of disposing instead of stopping with the item in hand' do
        expect(described_class.dispose_trash('rock', 'shroud', 'tap')).to be true
        expect(model.commands).to eq(['put my rock in my shroud', 'drop my rock'])
        expect(model.hand_name('right')).to be_nil
      end
    end

    context 'when the worn-trashcan put reply is lost after the item left the hand' do
      before { model.script = { 0 => :lost } }

      it 'reports success and works the worn trashcan as for an answered put' do
        expect(described_class.dispose_trash('rock', 'shroud', 'tap')).to be true
        expect(model.commands).to eq(['put my rock in my shroud', 'tap my shroud', 'tap my shroud'])
      end
    end

    context 'when the item has left the hand before the dispose command runs' do
      before { model.before_command = { 0 => ->(m) { m.hands['right'] = nil } } }

      it 'returns false and never gets a same-noun item from the backpack' do
        expect(described_class.dispose_trash('rock')).to be false
        expect(gets).to be_empty
        expect(model.pack.map { |obj| obj[:id] }).to eq(['202'])
        expect(model.trashed).to be_empty
      end

      it 'says the item is no longer in hand without claiming it was not disposed of' do
        described_class.dispose_trash('rock')
        expect(messages).to match(/'rock' is no longer in your hands \(it may already have been disposed of\)/)
        expect(messages).not_to match(/was not disposed of/)
      end
    end

    context 'when the game says the item is not held but the hands still show it' do
      before { model.script = { 0 => 'But you aren\'t holding that.' } }

      it 'never sends get and reports the failure' do
        expect(described_class.dispose_trash('rock')).to be false
        expect(gets).to be_empty
        expect(model.commands).to eq(['drop my rock'])
        expect(messages).to match(/Failed to dispose of 'rock'/)
      end
    end

    context 'when a retry prompt arrives but the item has left the hand' do
      before do
        model.script = {
          0 => lambda do |m|
            m.hands['right'] = nil
            'Something appears different about the rock, perhaps try doing that again.'
          end
        }
      end

      it 'does not fetch a same-noun item to retry with' do
        expect(described_class.dispose_trash('rock')).to be false
        expect(gets).to be_empty
        expect(model.pack.map { |obj| obj[:id] }).to eq(['202'])
        expect(model.commands).to eq(['drop my rock'])
      end
    end

    context 'when a retry prompt arrives and the item is still in hand' do
      before { model.script = { 0 => 'If you still wish to drop it, you will need to DROP it again.' } }

      it 'sends the command again and succeeds' do
        expect(described_class.dispose_trash('rock')).to be true
        expect(model.commands).to eq(['drop my rock', 'drop my rock'])
      end
    end

    context 'when a retry in the receptacle loop fails' do
      let(:room_objs) { ['waste bin', 'oak barrel'] }

      before do
        model.script = {
          0 => 'Something appears different about the rock, perhaps try doing that again.',
          1 => 'You can\'t do that.', 2 => 'You can\'t do that.', 3 => 'You can\'t do that.'
        }
      end

      it 'returns the retry result instead of running the remaining receptacles again' do
        expect(described_class.dispose_trash('rock')).to be false
        expect(model.commands).to eq(['put my rock in waste bin', 'put my rock in waste bin', 'put my rock in barrel', 'drop my rock'])
      end
    end

    it 'still gets an item that is not held before disposing of it' do
      model.hands['right'] = nil
      expect(described_class.dispose_trash('rock')).to be true
      expect(model.commands.map(&:strip)).to eq(['get my rock', 'drop my rock'])
      expect(model.trashed.map { |obj| obj[:id] }).to eq(['202'])
    end
  end
end
