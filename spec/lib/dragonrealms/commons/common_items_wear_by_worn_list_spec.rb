# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'ox'
require 'timeout'
require 'common/gameobj'
require 'common/xmlparser'
require 'dragonrealms/commons/common'
require 'dragonrealms/commons/common-items'

# DRCI.wear_item? counts a success reply only once the item is worn: in the
# worn list (GameObj.inv, from the worn-items stream) or out of both hands.
#
# The game stream is modelled as lines that arrive one per read: a send adds
# its lines to the end, get? takes the next one (an XML line goes through the
# real XMLParser into the real GameObj as it is read), and clear has nothing
# to drop, because a line not read yet has not arrived. So a reply can still
# be on its way when the next command is sent, as in the 2026-12 log this
# models:
#
#   >wear #129201569
#   You manage to remain upright!                 <- a war stomp; matches /^You manage/
#   >tie #129201569
#   You attach a soft gem pouch to your belt.     <- the WEAR's reply
#   Tie it off when it's empty?  Why?             <- the TIE's
RSpec.describe 'DRCI.wear_item? confirmed by the worn list and the hands' do
  subject(:drci) { Lich::DragonRealms::DRCI }

  let(:drc) { Lich::DragonRealms::DRC }
  let(:gameobj) { Lich::Common::GameObj }
  let(:parser) { Lich::Common::XMLParser.new }
  let(:pending) { [] }
  let(:sent) { [] }
  let(:reads) { [0] }

  pouch_id = '129201569'
  prompt = '<prompt time="1798388141">&gt;</prompt>'
  stomp = 'You manage to remain upright!'
  attach = 'You attach a soft gem pouch to your belt.'
  pouch_line = %(  a <a exist="#{pouch_id}" noun="pouch">soft gem pouch</a>)
  others = [
    '  a <a exist="128428005" noun="lootsack">heavy imperial weave cloth lootsack</a>',
    '  a <a exist="128427978" noun="quiver">sky blue thigh quiver embroidered with silvery stars and moons</a>'
  ].freeze

  def feed(*lines)
    lines.flatten.each { |l| Ox.sax_parse(parser, l, convert_special: false, symbolize: false, skip: :skip_none) }
  end

  def worn_list(*items)
    ["<clearStream id='inv' ifClosed=''/><pushStream id='inv'/>Your worn items are:", *items, '<popStream/>']
  end

  # The game's answer to a WEAR that worked: the hand tag and the worn list
  # first, then the reply (as in every WEAR reply in the 2026-12 logs).
  define_method(:worn_reply) do |*items, reply: attach|
    ['<right>Empty</right>', *worn_list(*items), reply, prompt]
  end

  # A send's entry is its lines, or { ahead: [...], lines: [...] }: the
  # +ahead+ lines go through the parser when the command is sent, before the
  # script reads anything (the parser running ahead of a script that is still
  # reading older lines), and only +lines+ are left to read.
  def game(*lines_per_send)
    allow(drc).to receive(:waitrt?)
    allow(drc).to receive(:clear)
    allow(drc).to receive(:put) do |message|
      sent << message
      raise "unexpected send: #{message}" if sent.size > lines_per_send.size

      entry = lines_per_send[sent.size - 1]
      if entry.is_a?(Hash)
        feed(entry[:ahead])
        entry = entry[:lines]
      end
      pending.concat(Array(entry))
    end
    # One queue for every reader, with get?'s production visibility: it is
    # private (lib/global_defs.rb defines it at the top level, and
    # spec_helper.rb makes its stand-in private too), so these stubs stay
    # private and an explicit receiver (DRC.get?) raises as it does in Lich.
    read = lambda do
      reads[0] += 1
      line = pending.shift
      if line&.include?('<')
        feed(line)
        line = line.gsub(/<[^>]*>/, '')
      end
      line
    end
    allow(drc).to receive(:get?) { read.call }
    allow(drci).to receive(:get?) { read.call }
    allow(drc).to receive(:pause) { sleep(0.001) }
    allow(drci).to receive(:sleep) { sleep(0.001) }
  end

  before do
    allow(XMLData).to receive(:game).and_return('DR')
    parser.instance_variable_set(:@game, 'DR')
    gameobj.clear_inv
    feed(worn_list(*others))
    gameobj.new_right_hand(pouch_id, 'pouch', 'soft gem pouch')
    gameobj.new_left_hand(nil, nil, 'Empty')
  end

  after { gameobj.clear_inv }

  context 'when a combat line matches before the WEAR is answered' do
    it 'reads on to its own reply, so the TIE after it reads the TIE reply' do
      game([stomp, *worn_reply(pouch_line, *others)],
           ["Tie it off when it's empty?  Why?", prompt])
      Timeout.timeout(5) do
        expect(drci.wear_item?("##{pouch_id}")).to be true
        expect(drci.tie_item_result("##{pouch_id}")).to eq(:empty)
      end
      expect(sent).to eq(["wear ##{pouch_id}", "tie ##{pouch_id} "])
    end

    it 'reads its own reply even when the parser already has the pouch worn' do
      # The hand tag and worn list are parsed while the script is still
      # reading the stomp, so the pouch reads as worn when the stomp matches.
      game({ ahead: ['<right>Empty</right>', *worn_list(pouch_line, *others)], lines: [stomp, attach, prompt] },
           ["Tie it off when it's empty?  Why?", prompt])
      Timeout.timeout(5) do
        expect(drci.wear_item?("##{pouch_id}")).to be true
        expect(drci.tie_item_result("##{pouch_id}")).to eq(:empty)
      end
    end

    # Other lines from the 2026-12 logs that match a WEAR success pattern
    # without being a WEAR reply: none names the item being worn.
    [
      'You struggle to begin a halting ruff on your copper zills.',
      'You slip out of concealment and blindside a jeol moradu!',
      'You spin around to face a jeol moradu.',
      'You manage to get out of the way of the spinning scythe!'
    ].each do |line|
      it "does not take #{line.inspect} for the reply when the parser is ahead" do
        game({ ahead: ['<right>Empty</right>', *worn_list(pouch_line, *others)], lines: [line, attach, prompt] },
             ["Tie it off when it's empty?  Why?", prompt])
        Timeout.timeout(5) do
          expect(drci.wear_item?("##{pouch_id}")).to be true
          expect(drci.tie_item_result("##{pouch_id}")).to eq(:empty)
        end
      end
    end

    it 'is false when its own reply is a refusal' do
      game([stomp, "You can't wear any more items like that.", prompt])
      Timeout.timeout(5) { expect(drci.wear_item?("##{pouch_id}")).to be false }
    end

    it 'is true when the item leaves the hands but the worn list has no id for it' do
      # A legacy worn list has no links, and an item can change id when worn.
      game([stomp, '<right>Empty</right>', *worn_list(*others), attach, prompt])
      Timeout.timeout(5) { expect(drci.wear_item?("##{pouch_id}")).to be true }
    end

    it 'is false, within the wait, when the WEAR is never answered' do
      game([stomp])
      real_now = Time.now
      ticks = 0
      allow(Time).to receive(:now) { real_now + (ticks += 1) }
      Timeout.timeout(5) { expect(drci.wear_item?("##{pouch_id}")).to be false }
    end

    it 'stops after a bounded number of reads when lines keep coming and the clock stands still' do
      game(Array.new(5_000) { stomp })
      allow(Time).to receive(:now).and_return(Time.at(1_798_388_141))
      Timeout.timeout(5) { expect(drci.wear_item?("##{pouch_id}")).to be false }
      bound = (drci::WEAR_CONFIRM_TIMEOUT / drci::WEAR_CONFIRM_POLL_INTERVAL).ceil + drci::WEAR_CONFIRM_MAX_LINES
      expect(reads[0]).to be <= bound + 1
    end
  end

  context "when the WEAR's reply does not name the item" do
    it 'is true once the item is worn, after the wait' do
      # No reply in the logs is worded like this; the worn list still decides.
      game(['<right>Empty</right>', *worn_list(pouch_line, *others), 'You put it on.', prompt])
      real_now = Time.now
      ticks = 0
      allow(Time).to receive(:now) { real_now + (ticks += 1) }
      Timeout.timeout(5) { expect(drci.wear_item?("##{pouch_id}")).to be true }
    end
  end

  context 'when the reply names the item before the matched text' do
    # Real reply, from the log in elanthia-online/dr-scripts#6688: /put it on/
    # matches mid-line, after the item's name.
    collar_id = '130000001'
    collar_reply = 'You dislocate the segments on your clerical collar into malleable positions, then put it on around your neck.'

    it 'is true at the reply, without the wait' do
      gameobj.new_right_hand(collar_id, 'collar', 'clerical collar')
      collar_line = %(  a <a exist="#{collar_id}" noun="collar">thin clerical collar</a>)
      game(['<right>Empty</right>', *worn_list(collar_line, *others), collar_reply, prompt])
      expect(drci).not_to receive(:wear_confirmed?)
      expect(drci.wear_item?("##{collar_id}")).to be true
    end
  end

  context 'when the WEAR is answered at once' do
    it 'is true at the first reply and leaves nothing for the next command' do
      game(worn_reply(pouch_line, *others), ['You tie up the soft gem pouch.', prompt])
      started = Time.now
      expect(drci.wear_item?("##{pouch_id}")).to be true
      expect(Time.now - started).to be < 1
      expect(drci.tie_item_result("##{pouch_id}")).to eq(:tied)
    end

    it 'is true for a name that resolves to the held pouch' do
      game(worn_reply(pouch_line, *others))
      expect(drci.wear_item?('soft pouch')).to be true
      expect(sent).to eq(['wear my soft pouch'])
    end

    it 'is false on a refusal' do
      game(["You can't wear that!", prompt])
      expect(drci.wear_item?("##{pouch_id}")).to be false
    end
  end

  context 'when the item in hand has no id to check' do
    it 'goes by the reply alone, as before (a name no held item matches)' do
      game([stomp])
      expect(drci.wear_item?('cowbell')).to be true
    end
  end
end
