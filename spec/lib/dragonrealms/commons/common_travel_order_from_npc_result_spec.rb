# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'timeout'
require 'ox'
require 'common/gameobj'
require 'dragonrealms/commons/common'
require 'dragonrealms/commons/common-items'
require 'dragonrealms/commons/common-travel'

# DRCT.order_from_npc_result through the real DRC.bput and the real DRCI hand
# readers, against a small model of the game stream, as in
# common_travel_order_item_result_spec.rb. find.lic is stubbed: each run of it
# sets the room's NPCs to what the example says find left behind.
#
# Verbatim from Emeshest's 2026-12-04 log (Shard, Diamond Street): the
# theurgist as DRRoom lists him, the sale and the no-coin refusal to
# "order 103 from theurgist". "You realize you don't have enough" is the
# reply theurgy.lic waits for from the monk.
RSpec.describe 'DRCT.order_from_npc_result' do
  let(:drc) { Lich::DragonRealms::DRC }
  let(:drct) { Lich::DragonRealms::DRCT }
  let(:gameobj) { Lich::Common::GameObj }
  let(:buffer) { [] }
  let(:sent) { [] }
  let(:finds) { [] }

  let(:theurgist) { 'pale black-robed theurgist' }
  let(:sold) { 'You decide to purchase the primer and pay the black-robed theurgist 250 Dokoras.' }
  let(:handed) { 'The theurgist hands you a parchment wolf primer.' }
  let(:quote) { 'The black-robed theurgist says, "That will be 250 Dokoras."' }
  let(:no_coins) { "You realize you don't have that much." }
  let(:hands_full) { 'You realize your hands are full, and stop.' }

  def hands(right: nil, left: nil)
    gameobj.new_right_hand(*(right || [nil, nil, 'Empty']))
    gameobj.new_left_hand(*(left || [nil, nil, 'Empty']))
  end

  # The game: the lines each successive send answers with (a String, an
  # Array of lines, or nil for silence). on_send runs before the lines are
  # queued, with the send's 1-based index.
  def game(*replies, &on_send)
    allow(drc).to receive(:put) do |message|
      sent << message
      on_send&.call(sent.size)
      buffer.concat(Array(replies[sent.size - 1]))
    end
  end

  # What each run of find leaves in the room, in order; the last repeats.
  def find_leaves(*npc_lists)
    allow(drc).to receive(:wait_for_script_to_complete) do |name, args|
      finds << [name, args]
      @room_npcs = npc_lists[[finds.size, npc_lists.size].min - 1]
    end
  end

  # Bounded well below BPUT_DEFAULT_TIMEOUT (15 s), so an example where bput
  # waits out its timeout fails instead of passing slowly.
  def result(npc = 'theurgist', number = 103, town = 'Shard')
    Timeout.timeout(3) { drct.order_from_npc_result(npc, number, town) }
  end

  def messages
    Lich::Messaging.messages.map { |m| m[:message] }
  end

  before do
    @room_npcs = [theurgist]
    allow(DRRoom).to receive(:npcs) { @room_npcs }
    find_leaves([theurgist])
    allow(drc).to receive(:waitrt?)
    allow(drc).to receive(:clear) { buffer.clear }
    allow(drc).to receive(:pause) { |_seconds| sleep(0.001) }
    allow(drc).to receive(:get?) { buffer.shift }
    allow(drc).to receive(:put).and_raise('sent a command the example did not expect')
    Lich::Messaging.clear_messages!
    gameobj.clear_inv
    hands
  end

  describe 'finding the NPC' do
    it 'runs find with the town in find\'s spelling, then orders by noun' do
      game([sold, handed])
      expect(result).to eq(:bought)
      expect(finds).to eq([['find', %w[shard theurgist]]])
      expect(sent).to eq(['order 103 from theurgist'])
    end

    it "passes 'boar' for Boar Clan" do
      find_leaves(['monk'])
      game([sold])
      expect(result('monk', 4, 'Boar Clan')).to eq(:bought)
      expect(finds).to eq([['find', %w[boar monk]]])
    end

    it 'leaves the town out when find does not know it' do
      game([sold])
      result('theurgist', 103, 'Hibarnhvidar')
      expect(finds).to eq([['find', ['theurgist']]])
    end

    it 'leaves the town out when none is given' do
      game([sold])
      result('theurgist', 103, nil)
      expect(finds).to eq([['find', ['theurgist']]])
    end

    it 'returns :not_found without ordering when find did not leave the NPC in the room' do
      find_leaves(['Sentinel Janeros'])
      expect(result).to eq(:not_found)
      expect(drc).not_to have_received(:put)
      expect(messages).to include('DRCT: Could not find theurgist, so not ordering 103.')
    end

    it 'does not take a longer word containing the noun for the NPC' do
      find_leaves(['theurgists'])
      expect(result).to eq(:not_found)
      expect(drc).not_to have_received(:put)
    end

    it 'treats a nil NPC list as an empty room' do
      find_leaves(nil)
      expect(result).to eq(:not_found)
    end

    it 'returns :hands_full without searching or ordering when both hands hold something' do
      hands(right: ['2222485', 'leather', 'rat-pelt leather'], left: ['2227674', 'cloth', 'burlap cloth'])
      expect(result).to eq(:hands_full)
      expect(finds).to be_empty
      expect(drc).not_to have_received(:put)
      expect(messages).to include('DRCT: Both hands are full, so not ordering 103 from theurgist.')
    end

    it 'orders with one hand free' do
      hands(right: ['2222485', 'leather', 'rat-pelt leather'])
      game([sold])
      expect(result).to eq(:bought)
    end
  end

  describe 'the replies' do
    it 'returns :no_coins after the quote and the refusal, without searching again' do
      game([quote, no_coins])
      expect(result).to eq(:no_coins)
      expect(sent).to eq(['order 103 from theurgist'])
      expect(finds.size).to eq(1)
    end

    it "returns :no_coins for the monk's wording" do
      find_leaves(['monk'])
      game(["You realize you don't have enough coins."])
      expect(result('monk', 4, 'Boar Clan')).to eq(:no_coins)
    end

    it 'returns :hands_full on the hands-full refusal' do
      game([hands_full])
      expect(result).to eq(:hands_full)
    end

    it 'is not fooled by the refusal quoted in speech' do
      game(["Mahtra says, \"#{no_coins}\"", sold])
      expect(result).to eq(:bought)
    end

    # Each ORDER pays, so a refusal line (perhaps answering another script's
    # command) must not make bput send it again (mrhoribu, lich-5#2537).
    [
      'Sorry, you may only type ahead 1 command.',
      '...wait 2 seconds.',
      'You are still stunned.'
    ].each do |refusal|
      it "sends the ORDER once when '#{refusal}' comes before the sale" do
        game([refusal, sold], [sold])
        expect(result).to eq(:bought)
        expect(sent).to eq(['order 103 from theurgist'])
      end
    end

    it 'sends the menu number as given, Integer or String' do
      game([sold], [sold])
      expect(result('theurgist', 103)).to eq(:bought)
      expect(result('theurgist', '103')).to eq(:bought)
      expect(sent).to eq(['order 103 from theurgist'] * 2)
    end

    # One ORDER per call: any outcome the known replies don't settle is
    # :timeout, never a second ORDER and never inferred from the hands
    # (OSXLich-Doug, lich-5#2537: Q1 on the retry, F4 on hand inference).
    context 'when the outcome is unknown' do
      before { stub_const('Lich::DragonRealms::DRC::BPUT_DEFAULT_TIMEOUT', 0.05) }

      let(:primer) { ['7766554', 'primer', 'parchment wolf primer'] }

      it 'returns :timeout on silence with the NPC still there, one search and one ORDER' do
        game(nil)
        expect(result).to eq(:timeout)
        expect(sent).to eq(['order 103 from theurgist'])
        expect(finds.size).to eq(1)
        expect(messages).to include('DRCT: No known reply from theurgist to order 103; not ordering again.')
      end

      it 'returns :timeout with one ORDER when the game refuses it with a type-ahead line' do
        game(['Sorry, you may only type ahead 1 command.'])
        expect(result).to eq(:timeout)
        expect(sent).to eq(['order 103 from theurgist'])
      end

      it 'returns :timeout without searching or ordering again when the NPC walked off during the order' do
        game(nil, [sold]) { |n| @room_npcs = [] if n == 1 }
        expect(result).to eq(:timeout)
        expect(finds.size).to eq(1)
        expect(sent).to eq(['order 103 from theurgist'])
      end

      it 'returns :timeout, not :bought, for an unmatched reply even when an item is handed over' do
        game(['The theurgist hands you a parchment wolf primer.']) { |_n| hands(right: primer) }
        expect(result).to eq(:timeout)
        expect(sent).to eq(['order 103 from theurgist'])
      end

      it 'returns :timeout with one ORDER for an unmatched reply when the NPC then walks off' do
        game(['The theurgist hands you a parchment wolf primer.']) do |_n|
          hands(right: primer)
          @room_npcs = []
        end
        expect(result).to eq(:timeout)
        expect(sent).to eq(['order 103 from theurgist'])
        expect(finds.size).to eq(1)
      end

      it 'returns :timeout, not :bought, when an unrelated GET fills a hand while a refused ORDER waits' do
        game(['Sorry, you may only type ahead 1 command.']) { |_n| hands(right: ['4400001', 'rock', 'small rock']) }
        expect(result).to eq(:timeout)
        expect(sent).to eq(['order 103 from theurgist'])
      end
    end
  end
end
