# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'timeout'
require_relative '../../../../lib/dragonrealms/commons/common'
require_relative '../../../../lib/dragonrealms/commons/common-items'

# DRCI.give_item? through the real DRC.bput, against a small model of the
# game stream: each send queues that send's next batch of lines and get?
# reads them back in order. Time.now is a fake clock that moves only when
# bput pauses, so the 35 s give timeout is measured, not slept.
#
# Where each line comes from (none invented):
# - Verrys quote, no-coin and ticket: dr-scripts spec/crossing-repair_spec.rb
#   (log of 2026-12-11; crossing-repair.lic NO_COIN cites the same log).
# - Catrox quote, no-coin and ticket: dr-scripts spec/crossing-repair_spec.rb
#   (log of 2026-12-09 23:50:38; Granzer says the same no-coin words).
# - The society clerk's "You will need more coin before I'll repair that.":
#   dr-scripts spec/workorders_spec.rb, spec text with no dated log
#   (unverified). It comes on the first give, before any quote.
# - "You can't hand this weapon to another person!": dr-scripts
#   crossing-repair.lic (commit 5fd40f15, 2018, holy weapons); source text
#   with no dated log, so where the line starts is unverified.
# - Rangu's "I don't work on those here.": dr-scripts spec/taskmaster_spec.rb,
#   no dated log (unverified).
# - The other players' lines are made-up test input in the speech frames
#   dr-scripts guards against: "Bob says, ..." (crossing-repair_spec.rb),
#   "Kalak says to Rangu, ..." (taskmaster.lic) and "Mallory asks Kaiva, ..."
#   (safe-room.lic). They are not claimed game output.
RSpec.describe 'DRCI.give_item? through the real DRC.bput' do
  let(:drc) { Lich::DragonRealms::DRC }
  let(:drci) { Lich::DragonRealms::DRCI }
  let(:buffer) { [] }
  let(:sent) { [] }
  let(:clock) { [Time.at(1_800_000_000)] }
  let!(:start) { clock.first }

  let(:verrys_quote) do
    %(The Crafty Lady Verrys looks over the hauberk and says, "I could repair that in about 10 roisaen, ) +
      %(and it would cost 243909 Kronars to do so.  If you agree, give it to me again.")
  end
  let(:verrys_no_coin) { %(Crafty Lady Verrys shakes her head with a sigh.  "Sorry, sir, but you don't have the coin for that.") }
  let(:verrys_ticket) do
    %(You hand the Crafty Lady Verrys 243909 Kronars, and she gives you back a repair ticket.  ) +
      %(She says, "This should be ready in about 10 roisaen.  Please don't lose this ticket!")
  end
  let(:catrox_quote) do
    %(Catrox looks over the hauberk and says, "That will cost 243909 Kronars to repair.  ) +
      %(Just give it to me again if you want, and I'll have it ready in 10 roisaen.")
  end
  let(:catrox_no_coin) { %(Catrox mutters, "You will need more coin if I am to be repairing that!") }
  let(:catrox_ticket) do
    %(You hand Catrox 243909 Kronars and he gives you back a repair ticket.  Catrox says, ) +
      %("I will complete this work for you in about 10 roisaen.  Please don't lose this ticket!  You must have it to reclaim your hauberk.")
  end
  let(:clerk_no_coin) { %(A clerk shakes his head and says, "You will need more coin before I'll repair that.") }
  let(:holy_weapon) { "You can't hand this weapon to another person!" }
  let(:wrong_material) { %(Rangu says, "I don't work on those here.") }

  # replies: { command => [lines for the 1st send, lines for the 2nd, ...] };
  # each entry is one line or an Array of lines that arrive in that order.
  def stream(replies)
    queues = replies.transform_values(&:dup)
    allow(Time).to receive(:now) { clock.first }
    allow(drc).to receive(:waitrt?)
    allow(drc).to receive(:clear) { buffer.clear }
    allow(drc).to receive(:pause) { |seconds| clock[0] = clock.first + (seconds || 0.1) }
    allow(drc).to receive(:get?) { buffer.shift }
    allow(drc).to receive(:put) do |message|
      sent << message
      buffer.concat(Array(Array(queues[message]).shift))
    end
  end

  def give(target, item = nil)
    Timeout.timeout(10) { drci.give_item?(target, item) }
  end

  def seconds_waited
    clock.first - start
  end

  def messages
    Lich::Messaging.messages.map { |entry| entry[:message] }
  end

  def coin_messages
    messages.grep(/wants more coin/)
  end

  before { Lich::Messaging.clear_messages! }

  describe 'a repairer turning the paying give down for want of coin' do
    it "Verrys: re-gives on her quote, then returns false at once on \"you don't have the coin for that\" and says so" do
      stream('give my hauberk to Verrys' => [verrys_quote, verrys_no_coin])

      expect(give('Verrys', 'hauberk')).to be(false)
      expect(sent).to eq(['give my hauberk to Verrys'] * 2)
      expect(seconds_waited).to be < 1
      expect(coin_messages).to eq(['DRCI: Verrys wants more coin than you are carrying.'])
      expect(messages.grep(/No match was found/)).to be_empty
    end

    it 'Catrox: re-gives on his quote, then returns false at once on "You will need more coin" and says so' do
      stream('give my hauberk to Catrox' => [catrox_quote, catrox_no_coin])

      expect(give('Catrox', 'hauberk')).to be(false)
      expect(sent).to eq(['give my hauberk to Catrox'] * 2)
      expect(seconds_waited).to be < 1
      expect(coin_messages).to eq(['DRCI: Catrox wants more coin than you are carrying.'])
      expect(messages.grep(/No match was found/)).to be_empty
    end

    it "the society clerk (spec-only wording) refuses on the first give, before any quote, and that is false too" do
      stream('give clerk' => [clerk_no_coin])

      expect(give('clerk')).to be(false)
      expect(sent).to eq(['give clerk'])
      expect(coin_messages).to eq(['DRCI: clerk wants more coin than you are carrying.'])
    end

    # Constructed variant (no log): the ticket line names her "the Crafty Lady
    # Verrys", so her own lines may start with the article too. Three
    # capitalised words before her name need the article group of the pattern.
    it 'takes the no-coin line when the repairer\'s title starts with "The"' do
      stream('give my hauberk to Verrys' => [verrys_quote, verrys_no_coin.sub('Crafty Lady', 'The Crafty Lady')])

      expect(give('Verrys', 'hauberk')).to be(false)
      expect(coin_messages).to eq(['DRCI: Verrys wants more coin than you are carrying.'])
    end

    it 'matches the repairer whatever case the caller wrote its name in' do
      stream('give my hauberk to verrys' => [verrys_quote, verrys_no_coin])

      expect(give('verrys', 'hauberk')).to be(false)
      expect(seconds_waited).to be < 1
    end
  end

  describe 'the other refusals a repairer gives' do
    it "returns false at once on the holy-weapon line, with no coin message" do
      stream('give my sword to Catrox' => [holy_weapon])

      expect(give('Catrox', 'sword')).to be(false)
      expect(sent).to eq(['give my sword to Catrox'])
      expect(seconds_waited).to be < 1
      expect(coin_messages).to be_empty
    end

    it %(returns false at once on "I don't work on those here", with no coin message) do
      stream('give my hammer to Rangu' => [wrong_material])

      expect(give('Rangu', 'hammer')).to be(false)
      expect(seconds_waited).to be < 1
      expect(coin_messages).to be_empty
    end
  end

  describe "another player's words cannot end the give" do
    it 'ignores "Bob says" repeating the Verrys no-coin line ahead of her ticket, so the paid repair is still true' do
      speech = %(Bob says, "Sorry, sir, but you don't have the coin for that.")
      stream('give my hauberk to Verrys' => [verrys_quote, [speech, verrys_ticket]])

      expect(give('Verrys', 'hauberk')).to be(true)
      expect(coin_messages).to be_empty
    end

    it 'ignores "Bob says" repeating the Catrox no-coin line ahead of his ticket' do
      speech = %(Bob says, "You will need more coin if I am to be repairing that!")
      stream('give my hauberk to Catrox' => [catrox_quote, [speech, catrox_ticket]])

      expect(give('Catrox', 'hauberk')).to be(true)
    end

    it 'ignores a player speaking TO the repairer ("Kalak says to Verrys, ...") although the line names her before the quote' do
      speech = %(Kalak says to Verrys, "Sorry, sir, but you don't have the coin for that.")
      stream('give my hauberk to Verrys' => [verrys_quote, [speech, verrys_ticket]])

      expect(give('Verrys', 'hauberk')).to be(true)
    end

    it 'ignores a player asking the repairer ("Mallory asks Catrox, ...")' do
      speech = %(Mallory asks Catrox, "You will need more coin if I am to be repairing that?")
      stream('give my hauberk to Catrox' => [catrox_quote, [speech, catrox_ticket]])

      expect(give('Catrox', 'hauberk')).to be(true)
    end

    it 'ignores a player who names the repairer inside the quote ("Bob says, \"Verrys? You will need more coin.\"")' do
      speech = %(Bob says, "Verrys? You will need more coin.")
      stream('give my hauberk to Verrys' => [verrys_quote, [speech, verrys_ticket]])

      expect(give('Verrys', 'hauberk')).to be(true)
    end

    it "ignores another repairer's no-coin line while giving to Verrys" do
      stream('give my hauberk to Verrys' => [verrys_quote, [catrox_no_coin, verrys_ticket]])

      expect(give('Verrys', 'hauberk')).to be(true)
    end

    it 'ignores a player repeating the holy-weapon line' do
      speech = %(Bob says, "You can't hand this weapon to another person!")
      stream('give my sword to Playerone' => [[speech, 'Playerone has accepted your offer.']])

      expect(give('Playerone', 'sword')).to be(true)
    end

    it %(ignores a player saying "I don't work on those here" to the repairer) do
      speech = %(Kalak says to Catrox, "I don't work on those here.")
      stream('give my hauberk to Catrox' => [[speech, catrox_quote], catrox_ticket])

      expect(give('Catrox', 'hauberk')).to be(true)
      expect(sent).to eq(['give my hauberk to Catrox'] * 2)
    end
  end

  describe 'replies give_item? already knew' do
    it 'Verrys: quote then ticket is still true' do
      stream('give my hauberk to Verrys' => [verrys_quote, verrys_ticket])

      expect(give('Verrys', 'hauberk')).to be(true)
      expect(sent).to eq(['give my hauberk to Verrys'] * 2)
    end

    it 'Catrox: quote then ticket is still true' do
      stream('give my hauberk to Catrox' => [catrox_quote, catrox_ticket])

      expect(give('Catrox', 'hauberk')).to be(true)
    end

    it 'a player accepting is still true' do
      stream('give my scroll to Playerone' => ['Playerone has accepted your offer.'])

      expect(give('Playerone', 'scroll')).to be(true)
    end

    it 'a player declining is still false, with no coin message' do
      stream('give my scroll to Playerone' => ['Playerone has declined the offer.'])

      expect(give('Playerone', 'scroll')).to be(false)
      expect(coin_messages).to be_empty
    end

    it 'no reply at all still waits out the 35 s and returns nil' do
      stream('give my scroll to Playerone' => [])

      expect(give('Playerone', 'scroll')).to be_nil
      expect(seconds_waited).to be >= 35
    end

    it 'a nil target still sends the give and times out to nil, without raising and without matching speech' do
      speech = %(Bob says, "You will need more coin.")
      stream('give my scroll to ' => [speech])

      expect(give(nil, 'scroll')).to be_nil
      expect(coin_messages).to be_empty
    end

    it 'a blank target matches no speaker either' do
      speech = %(Bob says, "You will need more coin.")
      stream('give my scroll to ' => [speech])

      expect(give('', 'scroll')).to be_nil
      expect(coin_messages).to be_empty
    end
  end
end
