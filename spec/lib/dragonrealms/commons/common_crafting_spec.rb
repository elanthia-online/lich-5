# frozen_string_literal: true

require 'timeout'
require_relative '../../../spec_helper'

# Load production code. common-items is loaded so DRCC reaches the real DRCI
# (and its pattern constants) whether this file runs alone or in the suite;
# common-travel likewise for the real DRCT.order_item in .check_consumables.
# common gives the real DRC.right_hand / DRC.left_hand (GameObj 'Empty' ->
# nil) in place of spec_helper's accessors, also whatever the load order.
# common/gameobj gives the real GameObj hands and worn list that DRCI.held_id
# and DRCI.worn_ref read (spec_helper's GameObj double has no inv).
require 'common/gameobj'
require 'dragonrealms/commons/common'
require 'dragonrealms/commons/common-items'
require 'dragonrealms/commons/common-travel'
require 'dragonrealms/commons/common-crafting'

DRCC = Lich::DragonRealms::DRCC unless defined?(DRCC)

describe DRCC do
  describe '.logbook_item' do
    let(:logbook) { 'outfitting' }
    let(:noun) { 'rucksack' }
    let(:container) { 'duffel bag' }

    before(:each) do
      allow(DRCI).to receive(:get_item?).and_return(true)
      allow(DRCI).to receive(:put_away_item?).and_return(true)
      allow(DRCI).to receive(:dispose_trash)
    end

    context 'when bundle succeeds' do
      it 'gets logbook, bundles item, and puts logbook away' do
        allow(DRC).to receive(:bput).and_return('You notate the')

        expect(DRCI).to receive(:get_item?).with('outfitting logbook').ordered
        expect(DRC).to receive(:bput).with('bundle my rucksack with my logbook',
                                           'You notate the',
                                           'This work order has expired',
                                           'The work order requires items of a higher quality',
                                           "That isn't the correct type of item for this work order.",
                                           'You need to be holding').ordered
        expect(DRCI).to receive(:put_away_item?).with('outfitting logbook', 'duffel bag').and_return(true).ordered

        DRCC.logbook_item(logbook, noun, container)
      end

      it 'does not dispose of the item' do
        allow(DRC).to receive(:bput).and_return('You notate the')

        expect(DRCI).not_to receive(:dispose_trash)

        DRCC.logbook_item(logbook, noun, container)
      end
    end

    context 'when work order has expired' do
      it 'disposes the crafted item via dispose_trash when work order has expired' do
        allow(DRC).to receive(:bput).and_return('This work order has expired')

        expect(DRCI).to receive(:dispose_trash).with('rucksack')

        DRCC.logbook_item(logbook, noun, container)
      end
    end

    context 'when item quality is too low' do
      it 'disposes the crafted item via dispose_trash when quality is below work order requirements' do
        allow(DRC).to receive(:bput).and_return('The work order requires items of a higher quality')

        expect(DRCI).to receive(:dispose_trash).with('rucksack')

        DRCC.logbook_item(logbook, noun, container)
      end
    end

    context 'when item is wrong type' do
      it 'disposes the crafted item via dispose_trash when item type does not match work order' do
        allow(DRC).to receive(:bput).and_return("That isn't the correct type of item for this work order.")

        expect(DRCI).to receive(:dispose_trash).with('rucksack')

        DRCC.logbook_item(logbook, noun, container)
      end
    end

    context 'when item is not in hand' do
      it 'retrieves the item from container and retries bundle' do
        allow(DRC).to receive(:bput).and_return('You need to be holding', 'You notate the')
        allow(DRCI).to receive(:get_item?).and_return(true)

        expect(DRCI).to receive(:get_item?).with('outfitting logbook').ordered
        expect(DRC).to receive(:bput).with('bundle my rucksack with my logbook',
                                           'You notate the',
                                           'This work order has expired',
                                           'The work order requires items of a higher quality',
                                           "That isn't the correct type of item for this work order.",
                                           'You need to be holding').and_return('You need to be holding').ordered
        expect(DRCI).to receive(:get_item?).with('rucksack', 'duffel bag').and_return(true).ordered
        expect(DRC).to receive(:bput).with('bundle my rucksack with my logbook',
                                           'You notate the',
                                           'This work order has expired',
                                           'The work order requires items of a higher quality',
                                           "That isn't the correct type of item for this work order.").and_return('You notate the').ordered

        DRCC.logbook_item(logbook, noun, container)
      end

      it 'does not retry bundle if item cannot be retrieved' do
        allow(DRC).to receive(:bput).and_return('You need to be holding')
        allow(DRCI).to receive(:get_item?).with('outfitting logbook').and_return(true)
        allow(DRCI).to receive(:get_item?).with('rucksack', 'duffel bag').and_return(false)

        expect(DRC).to receive(:bput).once

        DRCC.logbook_item(logbook, noun, container)
      end

      it 'disposes item if retry bundle returns expired' do
        allow(DRCI).to receive(:get_item?).with('outfitting logbook').and_return(true)
        allow(DRCI).to receive(:get_item?).with('rucksack', 'duffel bag').and_return(true)
        allow(DRC).to receive(:bput)
          .with('bundle my rucksack with my logbook',
                'You notate the',
                'This work order has expired',
                'The work order requires items of a higher quality',
                "That isn't the correct type of item for this work order.",
                'You need to be holding')
          .and_return('You need to be holding')
        allow(DRC).to receive(:bput)
          .with('bundle my rucksack with my logbook',
                'You notate the',
                'This work order has expired',
                'The work order requires items of a higher quality',
                "That isn't the correct type of item for this work order.")
          .and_return('This work order has expired')

        expect(DRCI).to receive(:dispose_trash).with('rucksack')

        DRCC.logbook_item(logbook, noun, container)
      end
    end

    context 'when putting logbook away' do
      it 'falls back to plain stow if container put fails' do
        allow(DRC).to receive(:bput).and_return('You notate the')
        allow(DRCI).to receive(:get_item?).with('outfitting logbook').and_return(true)
        allow(DRCI).to receive(:put_away_item?).with('outfitting logbook', 'duffel bag').and_return(false)
        allow(DRCI).to receive(:put_away_item?).with('outfitting logbook').and_return(true)

        expect(DRCI).to receive(:put_away_item?).with('outfitting logbook', 'duffel bag').ordered
        expect(DRCI).to receive(:put_away_item?).with('outfitting logbook').ordered

        DRCC.logbook_item(logbook, noun, container)
      end

      it 'does not call plain stow if container put succeeds' do
        allow(DRC).to receive(:bput).and_return('You notate the')
        allow(DRCI).to receive(:get_item?).with('outfitting logbook').and_return(true)
        allow(DRCI).to receive(:put_away_item?).with('outfitting logbook', 'duffel bag').and_return(true)

        expect(DRCI).not_to receive(:put_away_item?).with('outfitting logbook')

        DRCC.logbook_item(logbook, noun, container)
      end
    end
  end

  describe '.repair_own_tools' do
    let(:info) { { 'finisher-room' => 8776, 'finisher-number' => 6 } }
    let(:bag) { 'backpack' }
    let(:bag_items) { [] }
    let(:belt) { nil }
    let(:sent) { [] }
    let(:stowed) { [] }

    # An exit that escapes an example ends rspec early with status 0, which
    # would hide every later failure. Turn it into a failure of the example.
    around(:each) do |example|
      example.run
    rescue SystemExit
      raise 'repair_own_tools stopped the script where the example expected it to continue'
    end

    # Replies keyed by the repair command; any command not listed succeeds.
    # An Array value gives successive replies to the same command.
    # DRC.bput returns the matched text, so the stubs return the pattern constants.
    def stub_repair_replies(replies = {})
      allow(DRC).to receive(:bput) do |command, *_patterns|
        sent << command
        reply = replies.fetch(command, DRCC::REPAIR_SUCCESS)
        reply.is_a?(Array) ? (reply.shift || DRCC::REPAIR_SUCCESS) : reply
      end
    end

    before(:each) do
      allow(DRCC).to receive(:check_consumables)
      # get_crafting_item returns true when the item is in hand.
      allow(DRCC).to receive(:get_crafting_item).and_return(true)
      allow(DRCC).to receive(:stow_crafting_item) { |name, *_rest| stowed << name }
      allow(DRC).to receive(:right_hand).and_return('hammer')
      allow(DRC).to receive(:left_hand).and_return(nil)
    end

    context 'when the rub reply says the character is engaged' do
      before { stub_repair_replies('rub my hammer with my wire brush' => DRCC::REPAIR_ENGAGED) }

      it 'stows the tool once and the wire brush once' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(stowed.count('hammer')).to eq(1)
        expect(stowed.count('wire brush')).to eq(1)
      end

      it 'does not fetch or work on the remaining tools' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(DRCC).not_to have_received(:get_crafting_item).with('tongs', any_args)
        expect(sent).to eq(['rub my hammer with my wire brush'])
        expect(stowed).to eq(['wire brush', 'hammer'])
      end

      it 'tells the user why repairs stopped' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(Lich::Messaging.messages.map { |m| m[:message] }).to eq(['DRCC: Cannot repair in combat.'])
      end
    end

    context 'when the rub reply says the character cannot figure out how' do
      before { stub_repair_replies('rub my hammer with my wire brush' => DRCC::REPAIR_CONFUSED) }

      it 'stows the brush and the tool once each and skips the oil for that tool' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(stowed.first(2)).to eq(['wire brush', 'hammer'])
        expect(sent).not_to include('pour my oil on my hammer')
      end

      it 'moves on and repairs the next tool' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(sent).to eq(['rub my hammer with my wire brush',
                            'rub my tongs with my wire brush', 'pour my oil on my tongs'])
        expect(stowed).to eq(['wire brush', 'hammer', 'wire brush', 'oil', 'tongs'])
      end

      it 'names the tool it could not repair' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(Lich::Messaging.messages.map { |m| m[:message] })
          .to eq(['DRCC: Cannot repair hammer, skipping it.'])
      end
    end

    context 'when the pour reply says the character cannot figure out how after a successful rub' do
      before { stub_repair_replies('pour my oil on my hammer' => DRCC::REPAIR_CONFUSED) }

      it 'stows the brush, the oil and the tool once each and repairs the next tool' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(stowed).to eq(['wire brush', 'oil', 'hammer', 'wire brush', 'oil', 'tongs'])
      end
    end

    context 'when the pour reply says the character is engaged after a successful rub' do
      before { stub_repair_replies('pour my oil on my hammer' => DRCC::REPAIR_ENGAGED) }

      it 'stows the brush, the oil and the tool once each and skips the next tool' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(stowed).to eq(['wire brush', 'oil', 'hammer'])
        expect(sent).to eq(['rub my hammer with my wire brush', 'pour my oil on my hammer'])
      end
    end

    context 'when the pour reply is Pour what and the retry says the character is engaged' do
      before { stub_repair_replies('pour my oil on my hammer' => [DRCC::REPAIR_POUR_WHAT, DRCC::REPAIR_ENGAGED]) }

      it 'stows the oil and the tool once each and skips the next tool' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(sent).to eq(['rub my hammer with my wire brush', 'pour my oil on my hammer', 'pour my oil on my hammer'])
        expect(stowed).to eq(['wire brush', 'oil', 'hammer'])
      end

      it 'waits for the engaged reply on the retry and tells the user why repairs stopped' do
        result = DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(DRC).to have_received(:bput)
          .with('pour my oil on my hammer', DRCC::REPAIR_SUCCESS, DRCC::REPAIR_NOT_NEEDED, DRCC::REPAIR_ENGAGED, DRCC::REPAIR_CONFUSED)
        expect(Lich::Messaging.messages.map { |m| m[:message] }).to eq(['DRCC: Cannot repair in combat.'])
        expect(result).to eq(:engaged)
      end
    end

    context 'when the pour reply is Pour what and the retry succeeds' do
      before { stub_repair_replies('pour my oil on my hammer' => [DRCC::REPAIR_POUR_WHAT, DRCC::REPAIR_SUCCESS]) }

      it 'fetches more oil and goes on to the next tool' do
        result = DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(DRCC).to have_received(:check_consumables).with('oil', 8776, 6, bag, bag_items, belt)
        expect(stowed).to eq(['wire brush', 'oil', 'hammer', 'wire brush', 'oil', 'tongs'])
        expect(result).to be_nil
      end
    end

    describe 'return value' do
      it 'is :engaged when an engaged reply stops the repairs' do
        stub_repair_replies('rub my hammer with my wire brush' => DRCC::REPAIR_ENGAGED)

        expect(DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)).to eq(:engaged)
      end

      it 'is nil when every tool is worked through' do
        stub_repair_replies('rub my hammer with my wire brush' => DRCC::REPAIR_CONFUSED)

        expect(DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)).to be_nil
      end

      it 'is nil when no tool is eligible' do
        stub_repair_replies

        expect(DRCC.repair_own_tools(info, [], bag, bag_items, belt)).to be_nil
        expect(sent).to be_empty
      end
    end

    context 'when the last tool hits a stop reply' do
      before { stub_repair_replies('rub my tongs with my wire brush' => DRCC::REPAIR_ENGAGED) }

      it 'keeps the earlier repairs and stows the last tool once' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(stowed).to eq(['wire brush', 'oil', 'hammer', 'wire brush', 'tongs'])
      end
    end

    context 'when every reply succeeds' do
      before { stub_repair_replies }

      it 'rubs and oils every tool and stows each once' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(sent).to eq(['rub my hammer with my wire brush', 'pour my oil on my hammer',
                            'rub my tongs with my wire brush', 'pour my oil on my tongs'])
        expect(stowed).to eq(['wire brush', 'oil', 'hammer', 'wire brush', 'oil', 'tongs'])
      end
    end

    context 'when a tool is not damaged enough' do
      before { stub_repair_replies('rub my hammer with my wire brush' => DRCC::REPAIR_NOT_NEEDED) }

      it 'skips the oil for that tool and still repairs the next one' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(sent).to eq(['rub my hammer with my wire brush',
                            'rub my tongs with my wire brush', 'pour my oil on my tongs'])
        expect(stowed).to eq(['wire brush', 'hammer', 'wire brush', 'oil', 'tongs'])
      end
    end

    context 'when the repair is a Proper Forging Tool Care success before a stop reply' do
      before do
        stub_repair_replies('pour my oil on my hammer' => DRCC::REPAIR_ENGAGED)
        # Stubbed rather than set: depending on load order Flags is the spec mock or the production class.
        allow(Flags).to receive(:[]).and_call_original
        allow(Flags).to receive(:[]).with(DRCC::REPAIR_OWN_PROPER_FLAG).and_return(true)
        allow(Flags).to receive(:reset)
      end

      it 'still records the immunity and clears the flag' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(UserVars.immune_list.keys).to eq(['hammer'])
        expect(Flags).to have_received(:reset).with(DRCC::REPAIR_OWN_PROPER_FLAG).once
        expect(Flags).to have_received(:reset).with('proper-repair').once
      end
    end

    # Flags as the game thread sets them: DRParser.check_events matches each
    # line against every registered matcher (spec_helper stubs Flags.matchers
    # to {}, so the matchers are captured from Flags.add here). Only the
    # fragment 'Your excellent training in the ways of tool repair' is cited
    # (dr-scripts workorders.lic:147, mining-buddy.lic:30); the speech line
    # is unverified illustrative text.
    context 'with the Proper Forging Tool Care line' do
      let(:flags) { Lich::DragonRealms::Flags }
      let(:matchers) { {} }
      let(:proper_care_line) { 'Your excellent training in the ways of tool repair' }
      let(:spoofed_line) { 'Bob says, "Your excellent training in the ways of tool repair is wasted."' }

      def game_line(line)
        matchers.each do |key, regexes|
          match = regexes.lazy.map { |regex| line.match(regex) }.find(&:itself)
          flags.record_match(key, regexes, match) if match
        end
      end

      # +lines+ maps a repair command to the game line that arrives with it.
      def stub_repair_lines(lines, replies = {})
        allow(DRC).to receive(:bput) do |command, *_patterns|
          sent << command
          game_line(lines[command]) if lines[command]
          replies.fetch(command, DRCC::REPAIR_SUCCESS)
        end
      end

      before do
        allow(flags).to receive(:add).and_wrap_original do |original, key, *patterns|
          matchers[key] = original.call(key, *patterns)
        end
        allow(flags).to receive(:delete).and_wrap_original do |original, key|
          matchers.delete(key)
          original.call(key)
        end
      end

      after do
        flags.delete(DRCC::REPAIR_OWN_PROPER_FLAG)
        flags.delete('proper-repair')
      end

      it 'records the immunity for a caller that never added a proper-repair flag (taskmaster, remedy)' do
        stub_repair_lines('pour my oil on my hammer' => proper_care_line)

        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(UserVars.immune_list.keys).to eq(['hammer'])
      end

      it 'records the immunity when the line comes in a later pass with until_repaired' do
        replies = { 'rub my hammer with my wire brush' => [DRCC::REPAIR_SUCCESS, DRCC::REPAIR_SUCCESS, DRCC::REPAIR_NOT_NEEDED] }
        allow(DRC).to receive(:bput) do |command, *_patterns|
          sent << command
          game_line(proper_care_line) if command == 'pour my oil on my hammer' && sent.count(command) == 2
          (replies[command] || []).shift || DRCC::REPAIR_SUCCESS
        end

        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt, until_repaired: true)

        expect(sent.count('pour my oil on my hammer')).to eq(2)
        expect(UserVars.immune_list.keys).to eq(['hammer'])
      end

      it 'does not record the immunity when someone says the phrase, even past an unanchored caller flag' do
        flags.add('proper-repair', 'Your excellent training in the ways of tool repair') # as mining-buddy.lic:30 adds it
        stub_repair_lines('pour my oil on my hammer' => spoofed_line)

        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(UserVars.immune_list).to be_empty
      end

      it 'does not record the immunity from a caller flag that was already set before the call' do
        flags.add('proper-repair', 'Your excellent training in the ways of tool repair')
        flags['proper-repair'] = 'a match from before the call'
        stub_repair_lines({}, 'rub my hammer with my wire brush' => DRCC::REPAIR_NOT_NEEDED)

        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt)

        expect(UserVars.immune_list).to be_empty
      end

      it "leaves the caller's own proper-repair flag registered" do
        flags.add('proper-repair', 'Your excellent training in the ways of tool repair')
        stub_repair_lines({})

        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt)

        expect(matchers.keys).to eq(['proper-repair'])
      end

      it 'removes its own flag when repairs stop on an engaged reply' do
        stub_repair_lines({}, 'rub my hammer with my wire brush' => DRCC::REPAIR_ENGAGED)

        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt)

        expect(flags).to have_received(:add).with(DRCC::REPAIR_OWN_PROPER_FLAG, DRCC::REPAIR_OWN_PROPER_CARE)
        expect(matchers).to be_empty
      end

      it 'removes its own flag when a missing brush stops the script' do
        stub_repair_lines({})
        allow(DRCC).to receive(:get_crafting_item).with('wire brush', any_args).and_raise(SystemExit)

        expect { DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt) }.to raise_error(SystemExit)
        expect(matchers).to be_empty
      end
    end

    context 'when the rub reply times out' do
      before { stub_repair_replies('rub my hammer with my wire brush' => '') }

      it 'puts the brush and the tool away, skips the oil and repairs the next tool' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(sent).to eq(['rub my hammer with my wire brush',
                            'rub my tongs with my wire brush', 'pour my oil on my tongs'])
        expect(stowed).to eq(['wire brush', 'hammer', 'wire brush', 'oil', 'tongs'])
      end

      it 'says which tool it left' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(Lich::Messaging.messages.map { |m| m[:message] })
          .to eq(["DRCC: No reply to 'rub my hammer with my wire brush'. Leaving hammer for now."])
      end
    end

    context 'when the pour reply times out' do
      before { stub_repair_replies('pour my oil on my hammer' => '') }

      it 'puts the oil and the tool away and repairs the next tool' do
        result = DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(stowed).to eq(['wire brush', 'oil', 'hammer', 'wire brush', 'oil', 'tongs'])
        expect(Lich::Messaging.messages.map { |m| m[:message] })
          .to eq(["DRCC: No reply to 'pour my oil on my hammer'. Leaving hammer for now."])
        expect(result).to be_nil
      end
    end

    context 'when the pour reply is Pour what and the retry says not damaged enough' do
      before { stub_repair_replies('pour my oil on my hammer' => [DRCC::REPAIR_POUR_WHAT, DRCC::REPAIR_NOT_NEEDED]) }

      it 'waits for not damaged enough on the retry, puts the oil away and repairs the next tool' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(DRC).to have_received(:bput)
          .with('pour my oil on my hammer', DRCC::REPAIR_SUCCESS, DRCC::REPAIR_NOT_NEEDED, DRCC::REPAIR_ENGAGED, DRCC::REPAIR_CONFUSED)
        expect(stowed).to eq(['wire brush', 'oil', 'hammer', 'wire brush', 'oil', 'tongs'])
        expect(Lich::Messaging.messages).to be_empty
      end
    end

    context 'when the pour reply is Pour what and the retry times out' do
      before { stub_repair_replies('pour my oil on my hammer' => [DRCC::REPAIR_POUR_WHAT, '']) }

      it 'puts the oil and the tool away, says so and repairs the next tool' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(stowed).to eq(['wire brush', 'oil', 'hammer', 'wire brush', 'oil', 'tongs'])
        expect(Lich::Messaging.messages.map { |m| m[:message] })
          .to eq(["DRCC: No reply to 'pour my oil on my hammer'. Leaving hammer for now."])
      end
    end

    context 'when the pour reply is Pour what and the oil re-GET times out' do
      before do
        stub_repair_replies('pour my oil on my hammer' => [DRCC::REPAIR_POUR_WHAT])
        oil_gets = [true, false, true] # hammer's oil, its re-GET after Pour what (timed out), tongs' oil
        allow(DRCC).to receive(:get_crafting_item).with('oil', any_args) { oil_gets.shift }
      end

      it 'sends no second pour, puts the oil and the tool away, says so and repairs the next tool' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(sent.count('pour my oil on my hammer')).to eq(1)
        expect(stowed).to eq(['wire brush', 'oil', 'hammer', 'wire brush', 'oil', 'tongs'])
        expect(Lich::Messaging.messages.map { |m| m[:message] })
          .to eq(['DRCC: Got no reply getting oil. Leaving hammer for now.'])
        expect(sent).to include('pour my oil on my tongs')
      end
    end

    context 'when the tool GET fails and the right hand holds something else' do
      before do
        stub_repair_replies
        allow(DRCC).to receive(:get_crafting_item).with('hammer', any_args).and_return(false)
        allow(DRC).to receive(:right_hand).and_return('tongs')
      end

      it 'does not work on the tool it does not hold' do
        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt)

        expect(sent).to be_empty
        expect(DRCC).not_to have_received(:get_crafting_item).with('wire brush', any_args)
        expect(stowed).to be_empty
      end
    end

    context 'when the tool GET times out but the tool is already in the right hand' do
      before do
        stub_repair_replies
        allow(DRCC).to receive(:get_crafting_item).with('hammer', any_args).and_return(false)
        allow(DRC).to receive(:right_hand).and_return('forging hammer')
      end

      it 'repairs the tool it holds' do
        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt)

        expect(sent).to eq(['rub my hammer with my wire brush', 'pour my oil on my hammer'])
        expect(stowed).to eq(['wire brush', 'oil', 'hammer'])
      end
    end

    # get_crafting_item without skip_exit returns false only when its reply
    # timed out (a final failure stops the script inside it).
    context 'when the brush GET times out' do
      before do
        stub_repair_replies
        allow(DRCC).to receive(:get_crafting_item).with('wire brush', any_args).and_return(false, true)
      end

      it 'does not rub, puts the tool away and repairs the next tool' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(sent).to eq(['rub my tongs with my wire brush', 'pour my oil on my tongs'])
        expect(stowed).to eq(['hammer', 'wire brush', 'oil', 'tongs'])
      end

      it 'says which tool it left' do
        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)

        expect(Lich::Messaging.messages.map { |m| m[:message] })
          .to eq(['DRCC: Got no reply getting wire brush. Leaving hammer for now.'])
      end
    end

    # A lagging game answers commands in order, so a brush or oil whose GET
    # timed out can land in hand while the tool goes back (#2320 shows a
    # 3.5-minute stall followed by the replies in order). The GameObj hands
    # are the real ones (DRCI.held_ids and held_id read them); the PUT of
    # the tool is where the late supply arrives.
    context 'when a timed-out supply lands in hand while the tool goes back' do
      let(:hammer) { ['5100001', 'hammer', 'forging hammer'] }
      let(:brush) { ['5100002', 'brush', 'wire brush'] }
      let(:old_brush) { ['5100003', 'brush', 'stiff wire brush'] }
      let(:oil) { ['5100004', 'oil', 'oil'] }

      def hands(right: nil, left: nil)
        Lich::Common::GameObj.new_right_hand(*(right || [nil, nil, 'Empty']))
        Lich::Common::GameObj.new_left_hand(*(left || [nil, nil, 'Empty']))
      end

      # The tool comes into the right hand on its GET; +late+ lands in the
      # left hand during the PUT of the tool.
      def late_arrival(late, left_before: nil)
        hands(left: left_before)
        allow(DRCC).to receive(:get_crafting_item).with('hammer', any_args) do
          hands(right: hammer, left: left_before)
          true
        end
        allow(DRCC).to receive(:stow_crafting_item) do |name, *_rest|
          stowed << name
          hands(left: late) if name == 'hammer'
          hands if name == "##{late[0]}"
          true
        end
      end

      after { hands }

      it 'puts the brush away by id after the tool, without rubbing' do
        stub_repair_replies
        allow(DRCC).to receive(:get_crafting_item).with('wire brush', any_args).and_return(false)
        late_arrival(brush)

        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt)

        expect(sent).to be_empty
        expect(stowed).to eq(['hammer', '#5100002'])
        expect(DRCI.held_ids).to be_empty
      end

      it 'puts away oil whose re-GET after Pour what timed out' do
        stub_repair_replies('pour my oil on my hammer' => [DRCC::REPAIR_POUR_WHAT])
        oil_gets = [true, false]
        allow(DRCC).to receive(:get_crafting_item).with('oil', any_args) { oil_gets.shift }
        late_arrival(oil)

        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt)

        expect(stowed).to eq(['wire brush', 'oil', 'hammer', '#5100004'])
      end

      it 'puts the late supply away before stopping for engagement' do
        stub_repair_replies('rub my hammer with my wire brush' => DRCC::REPAIR_ENGAGED)
        late_arrival(brush)

        expect(DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt)).to eq(:engaged)
        expect(stowed).to eq(['wire brush', 'hammer', '#5100002'])
      end

      it 'leaves a brush the caller already held when the tool was taken out' do
        stub_repair_replies
        allow(DRCC).to receive(:get_crafting_item).with('wire brush', any_args).and_return(false)
        hands(left: old_brush)
        allow(DRCC).to receive(:get_crafting_item).with('hammer', any_args) do
          hands(right: hammer, left: old_brush)
          true
        end
        allow(DRCC).to receive(:stow_crafting_item) do |name, *_rest|
          stowed << name
          hands(left: old_brush) if name == 'hammer'
          true
        end

        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt)

        expect(stowed).to eq(['hammer'])
      end

      it 'sends nothing more when no supply arrived' do
        stub_repair_replies
        allow(DRCC).to receive(:get_crafting_item).with('wire brush', any_args).and_return(false)
        hands
        allow(DRCC).to receive(:get_crafting_item).with('hammer', any_args) do
          hands(right: hammer)
          true
        end
        allow(DRCC).to receive(:stow_crafting_item) do |name, *_rest|
          stowed << name
          hands
          true
        end

        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt)

        expect(stowed).to eq(['hammer'])
      end
    end

    context 'when putting the brush away fails' do
      before do
        stub_repair_replies
        allow(DRCC).to receive(:stow_crafting_item) do |name, *_rest|
          stowed << name
          name != 'wire brush'
        end
      end

      it 'says what it could not put away' do
        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt)

        expect(Lich::Messaging.messages.map { |m| m[:message] })
          .to eq(['DRCC: Could not put away wire brush while repairing hammer.'])
      end
    end

    describe 'the tools argument' do
      before { stub_repair_replies }

      it 'takes a single tool name as a String (mining-buddy passes one)' do
        DRCC.repair_own_tools(info, 'pick', bag, bag_items, belt)

        expect(sent).to eq(['rub my pick with my wire brush', 'pour my oil on my pick'])
      end

      it "drops immune tools from the caller's own Array (taskmaster reads it back)" do
        UserVars.immune_list = { 'pestle' => Time.now + 600 }
        tools = %w[pestle mortar]

        DRCC.repair_own_tools(info, tools, bag, bag_items, belt)

        expect(tools).to eq(['mortar'])
      end
    end

    context 'without until_repaired (the default)' do
      before { stub_repair_replies }

      it 'rubs and oils each tool once, even though the game never said not damaged enough' do
        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt)

        expect(sent).to eq(['rub my hammer with my wire brush', 'pour my oil on my hammer'])
      end
    end

    context 'with until_repaired: true' do
      let(:rub) { 'rub my hammer with my wire brush' }
      let(:pour) { 'pour my oil on my hammer' }

      it 'repeats the rub and the pour until the game says not damaged enough' do
        stub_repair_replies(rub => [DRCC::REPAIR_SUCCESS, DRCC::REPAIR_SUCCESS, DRCC::REPAIR_NOT_NEEDED])

        result = DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt, until_repaired: true)

        expect(sent).to eq([rub, pour, rub, pour, rub])
        expect(stowed).to eq(['wire brush', 'oil', 'wire brush', 'oil', 'wire brush', 'hammer'])
        expect(result).to be_nil
      end

      it 'stops when the oil says not damaged enough' do
        stub_repair_replies(pour => [DRCC::REPAIR_SUCCESS, DRCC::REPAIR_NOT_NEEDED])

        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt, until_repaired: true)

        expect(sent).to eq([rub, pour, rub, pour])
      end

      it 'stops at REPAIR_OWN_MAX_PASSES passes, says so and goes on to the next tool' do
        stub_repair_replies

        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt, until_repaired: true)

        expect(sent.count(rub)).to eq(DRCC::REPAIR_OWN_MAX_PASSES)
        expect(sent.count(pour)).to eq(DRCC::REPAIR_OWN_MAX_PASSES)
        expect(sent.count('rub my tongs with my wire brush')).to eq(DRCC::REPAIR_OWN_MAX_PASSES)
        expect(Lich::Messaging.messages.map { |m| m[:message] })
          .to eq(["DRCC: Stopped repairing hammer after 10 passes without a 'not damaged enough' reply.",
                  "DRCC: Stopped repairing tongs after 10 passes without a 'not damaged enough' reply."])
      end

      it 'caps the passes at 10' do
        expect(DRCC::REPAIR_OWN_MAX_PASSES).to eq(10)
      end

      it 'stops all repairs on an engaged reply in a later pass and puts the tool away once' do
        stub_repair_replies(rub => [DRCC::REPAIR_SUCCESS, DRCC::REPAIR_ENGAGED])

        result = DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt, until_repaired: true)

        expect(result).to eq(:engaged)
        expect(sent).to eq([rub, pour, rub])
        expect(stowed.count('hammer')).to eq(1)
        expect(DRCC).not_to have_received(:get_crafting_item).with('tongs', any_args)
      end

      it 'leaves only that tool when a reply in a later pass times out' do
        stub_repair_replies(pour                              => [DRCC::REPAIR_SUCCESS, ''],
                            'rub my tongs with my wire brush' => DRCC::REPAIR_NOT_NEEDED)

        DRCC.repair_own_tools(info, %w[hammer tongs], bag, bag_items, belt, until_repaired: true)

        expect(sent).to eq([rub, pour, rub, pour, 'rub my tongs with my wire brush'])
        expect(stowed).to eq(['wire brush', 'oil', 'wire brush', 'oil', 'hammer', 'wire brush', 'tongs'])
      end

      it 'fetches more oil on Pour what in a later pass and keeps going' do
        stub_repair_replies(rub  => [DRCC::REPAIR_SUCCESS, DRCC::REPAIR_SUCCESS, DRCC::REPAIR_NOT_NEEDED],
                            pour => [DRCC::REPAIR_SUCCESS, DRCC::REPAIR_POUR_WHAT, DRCC::REPAIR_SUCCESS])

        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt, until_repaired: true)

        expect(DRCC).to have_received(:check_consumables).with('oil', 8776, 6, bag, bag_items, belt)
        expect(sent).to eq([rub, pour, rub, pour, pour, rub])
      end

      it 'checks the brush and the oil for one use per tool, as without it' do
        stub_repair_replies(rub => DRCC::REPAIR_NOT_NEEDED)

        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt, until_repaired: true)

        expect(DRCC).to have_received(:check_consumables).with('oil', 8776, 6, bag, bag_items, belt, 1)
        expect(DRCC).to have_received(:check_consumables).with('wire brush', 8776, 10, bag, bag_items, belt, 1)
      end
    end

    # The real get_crafting_item against a scripted game: each command gets
    # the lines listed for it, matched like the real DRC.bput (String
    # patterns as /p/i, the matched text returned, '' on a timeout). A line
    # no pattern matches raises, as the real bput would sit out its timeout.
    # Cited game text: 'You get' (GET_CRAFTING_SUCCESS), 'What were you
    # referring to?' (GET_CRAFTING_NOT_FOUND_WERE), 'You need a free hand'
    # (GET_CRAFTING_NO_FREE_HAND). The rest of each GET line and the
    # 'Roundtime' line around REPAIR_SUCCESS are unverified illustrative text.
    context 'with the real get_crafting_item and a missing brush or oil' do
      let(:gameobj) { Lich::Common::GameObj }
      let(:hammer) { ['9000001', 'hammer', 'forging hammer'] }
      let(:brush) { ['9000003', 'brush', 'wire brush'] }
      let(:replies) { Hash.new { |_h, command| raise "unexpected command #{command.inspect}" } }
      let(:effects) { {} }
      let(:failing_stows) { [] }

      def hands(right: nil, left: nil)
        gameobj.new_right_hand(*(right || [nil, nil, 'Empty']))
        gameobj.new_left_hand(*(left || [nil, nil, 'Empty']))
      end

      def held
        [gameobj.right_hand, gameobj.left_hand].map(&:name).reject { |name| name == 'Empty' }
      end

      def game(command, *lines, &effect)
        replies[command] = lines
        effects[command] = effect if effect
      end

      before do
        hands
        allow(DRCC).to receive(:get_crafting_item).and_call_original
        allow(DRC).to receive(:right_hand).and_call_original
        allow(DRC).to receive(:left_hand).and_call_original
        allow(DRCC).to receive(:waitrt?)
        allow(DRCC).to receive(:pause)
        allow(DRC).to receive(:beep)
        allow(DRC).to receive(:bput) do |command, *patterns|
          sent << command
          line = replies[command].shift.to_s
          effects.delete(command)&.call
          match = patterns.flatten.lazy.map { |p| line.match(p.is_a?(Regexp) ? p : /#{p}/i) }.find(&:itself)
          raise "real bput would wait out its timeout: #{line.inspect}" if match.nil? && !line.empty?

          match ? match.to_a.first : ''
        end
        # Puts the item away: it leaves whichever hand holds it. A name in
        # failing_stows fails once and stays in hand.
        allow(DRCC).to receive(:stow_crafting_item) do |name, *_rest|
          stowed << name
          next false if failing_stows.delete(name)

          ref = name.delete_prefix('#')
          if [gameobj.right_hand.id, gameobj.right_hand.name].any? { |v| v.to_s.include?(ref) } then hands(left: [gameobj.left_hand.id, gameobj.left_hand.noun, gameobj.left_hand.name])
          elsif [gameobj.left_hand.id, gameobj.left_hand.name].any? { |v| v.to_s.include?(ref) } then hands(right: [gameobj.right_hand.id, gameobj.right_hand.noun, gameobj.right_hand.name])
          end
          true
        end
        game('get my hammer', 'You get a forging hammer from inside your backpack.') { hands(right: hammer) }
      end

      after { hands }

      it 'still stops the script on a missing brush, but puts the tool away first' do
        game('get my wire brush', 'What were you referring to?')

        expect { DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt) }.to raise_error(SystemExit)
        expect(stowed).to eq(['hammer'])
        expect(held).to be_empty
      end

      it 'still stops the script when a brush left in hand blocks the oil GET, but puts the tool and the brush away first' do
        game('get my wire brush', 'You get a wire brush from inside your backpack.') { hands(right: hammer, left: brush) }
        game('rub my hammer with my wire brush', 'Roundtime: 5 sec.')
        game('get my oil', 'You need a free hand to pick that up.')
        failing_stows << 'wire brush' # the first put-away of the brush fails and leaves it in hand

        expect { DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt) }.to raise_error(SystemExit)
        expect(stowed).to eq(['wire brush', 'hammer', '#9000003'])
        expect(held).to be_empty
        expect(Lich::Messaging.messages.map { |m| m[:message] })
          .to include('DRCC: Could not put away wire brush while repairing hammer.')
      end
    end

    # Runs the real stow_crafting_item. Tie attempts are counted whether they
    # go through DRCI.tie_item? (DRCI is the spec_helper mock or the real
    # module, depending on load order) or straight through DRC.bput, so the
    # examples hold however the belt tie is implemented. The first tie
    # succeeds; any later tie finds nothing in hand and fails, and safe-room
    # raises, so a second tie that falls back to it fails the example at once.
    context 'with the real stow_crafting_item and a belt tool' do
      let(:belt) { { 'name' => 'forging belt', 'items' => ['hammer'] } }
      let(:tie_command) { 'tie my hammer to my forging belt' }
      let(:tie_replies) { ['You tie your hammer to your forging belt.'] }

      def next_tie_reply
        sent << tie_command
        tie_replies.shift || 'Tie what?'
      end

      def stub_belt_replies(rub_reply)
        allow(DRCI).to receive(:tie_item?).with('hammer', 'forging belt') { next_tie_reply.start_with?('You tie') }
        allow(DRC).to receive(:bput) do |command, *_patterns|
          next next_tie_reply if command == tie_command

          sent << command
          case command
          when 'rub my hammer with my wire brush' then rub_reply
          when /^put my / then 'You put'
          else DRCC::REPAIR_SUCCESS
          end
        end
      end

      before do
        allow(DRCC).to receive(:stow_crafting_item).and_call_original
        allow(DRC).to receive(:wait_for_script_to_complete).and_raise('safe-room run')
        allow(DRCT).to receive(:walk_to)
      end

      it 'ties the tool once and never sends it to the safe room when engaged' do
        stub_belt_replies(DRCC::REPAIR_ENGAGED)

        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt)

        expect(sent.count(tie_command)).to eq(1)
        expect(sent).to eq(['rub my hammer with my wire brush', 'put my wire brush in my backpack', tie_command])
      end

      it 'ties the tool once and never sends it to the safe room when it cannot figure out how' do
        stub_belt_replies(DRCC::REPAIR_CONFUSED)

        DRCC.repair_own_tools(info, %w[hammer], bag, bag_items, belt)

        expect(sent.count(tie_command)).to eq(1)
        expect(sent).to eq(['rub my hammer with my wire brush', 'put my wire brush in my backpack', tie_command])
      end
    end
  end

  # 2026-12-22 player log: in the Crossing private forge with Shard as
  # hometown, smith run with 'here' walked to Shard three times.
  describe '.current_crafting_town and .crafting_town' do
    let(:settings) { OpenStruct.new(hometown: 'Shard') }

    before do
      allow(DRCC).to receive(:get_data).with('crafting').and_return(
        'blacksmithing' => { 'Shard' => {}, 'Crossing' => {}, 'Riverhaven' => {} },
        'tailoring'     => { 'Crossing' => {} }
      )
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 1, location: nil))
    end

    after { XMLData.room_title = '' }

    {
      '[[Crossing Forging Society, A Private Forge]]' => 'Crossing',
      '[[The Crossing, Trothfang Street]]'            => 'Crossing',
      '[[Shard Forging Society, Supply Stand]]'       => 'Shard',
      '[[Segoltha River, Midstream]]'                 => nil,
      '[[Riverbank Trail, near the Crossing]]'        => nil,
      ''                                              => nil
    }.each do |title, town|
      it "finds #{town.inspect} in the title #{title.inspect}" do
        XMLData.room_title = title
        expect(DRCC.current_crafting_town).to eq(town)
      end
    end

    it "takes the map's location for the room before the title" do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 1, location: 'Shard'))
      XMLData.room_title = '[[The Crossing, Trothfang Street]]'
      expect(DRCC.current_crafting_town).to eq('Shard')
    end

    it 'falls to the title when the location names no crafting town' do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 1, location: 'Therengia'))
      XMLData.room_title = '[[Crossing Forging Society, Supplies]]'
      expect(DRCC.current_crafting_town).to eq('Crossing')
    end

    it 'copes with no current room' do
      allow(Room).to receive(:current).and_return(nil)
      XMLData.room_title = '[[Crossing Forging Society, Supplies]]'
      expect(DRCC.current_crafting_town).to eq('Crossing')
    end

    it "only names towns the discipline's crafting data has" do
      XMLData.room_title = '[[Shard Forging Society, Supply Stand]]'
      expect(DRCC.current_crafting_town('tailoring')).to be_nil
      expect(DRCC.current_crafting_town('engineering')).to be_nil
    end

    it 'is the crafting hometown without here, wherever the character is' do
      XMLData.room_title = '[[Crossing Forging Society, A Private Forge]]'
      expect(DRCC.crafting_town(settings)).to eq('Shard')
      expect(DRCC.crafting_town(OpenStruct.new(hometown: 'Shard', force_crafting_town: 'Riverhaven'))).to eq('Riverhaven')
    end

    it 'is the town the character is in with here' do
      XMLData.room_title = '[[Crossing Forging Society, A Private Forge]]'
      expect(DRCC.crafting_town(settings, here: true)).to eq('Crossing')
    end

    it 'is the crafting hometown with here when the room names no town' do
      XMLData.room_title = '[[Segoltha River, Midstream]]'
      expect(DRCC.crafting_town(settings, here: true)).to eq('Shard')
    end

    # Rooms whose location and title name no town (map of 2026-12-21):
    # the town is the one whose crafting data lists the room.
    context 'when the room names no town but the crafting data lists it' do
      let(:crafting) do
        {
          'blacksmithing' => {
            'Crossing'       => { 'stock-room' => 8775, 'anvils' => [8909, 19_252], 'stock-number' => 5 },
            'Leth Deriel'    => { 'stock-room' => 8775, 'anvils' => [8909, 19_252], 'stock-number' => 5 },
            'Volcano'        => { 'stock-room' => 19_243, 'npc-rooms' => [19_252], 'anvils' => [19_252], 'private_forge' => 52_505 },
            'Shard'          => { 'stock-room' => 4434, 'crucibles' => [16_410] },
            "Shadow's Reach" => { 'stock-room' => 16_405, 'crucibles' => [16_410], 'private_forge' => 52_506 },
            'Ratha'          => { 'stock-room' => 10_758, 'npc-rooms' => [10_757], 'crucibles' => [10_757] }
          },
          'artificing'    => { 'Shard' => { 'stock-room' => 14_773, 'idle-room' => 14_773 }, 'Crossing' => {} }
        }
      end

      def stand_in(id, location, title)
        room = OpenStruct.new(id: id, location: location)
        allow(Room).to receive(:current).and_return(room)
        XMLData.room_title = title
        room
      end

      before { allow(DRCC).to receive(:get_data).with('crafting').and_return(crafting) }

      it 'finds Ratha in its foundry, in "Qi\'Reshalia"' do
        stand_in(10_757, "Qi'Reshalia", '[[Forging Society, Foundry]]')
        expect(DRCC.current_crafting_town).to eq('Ratha')
      end

      it 'finds the Volcano in its private forge, which has no location' do
        stand_in(52_505, nil, '[[Lava Forge, A Private Forge]]')
        expect(DRCC.current_crafting_town).to eq('Volcano')
      end

      it "finds Shard for artificing in the Tower of Enchantment, in \"Ilithi\"" do
        stand_in(14_773, 'Ilithi', '[[Tower of Enchantment, Supply Store]]')
        expect(DRCC.current_crafting_town('artificing')).to eq('Shard')
      end

      it "takes the town whose stock room is nearest when several list the room" do
        room = stand_in(16_410, 'Ilithi', '[[Reach Forge, Eastern Foundry]]')
        expect(room).to receive(:find_nearest).with([4434, 16_405]).and_return(16_405)
        expect(DRCC.current_crafting_town).to eq("Shadow's Reach")
      end

      it 'takes the Volcano over Crossing and Leth Deriel for its own forge' do
        room = stand_in(19_252, 'Therengia', '[[Lava Forge, Forge]]')
        expect(room).to receive(:find_nearest).with([8775, 19_243]).and_return(19_243)
        expect(DRCC.current_crafting_town).to eq('Volcano')
      end

      it 'takes the first listing town, with no path search, when they share a stock room' do
        crafting['blacksmithing'].delete('Volcano')
        room = stand_in(19_252, 'Therengia', '[[Lava Forge, Forge]]')
        expect(room).not_to receive(:find_nearest)
        expect(DRCC.current_crafting_town).to eq('Crossing')
      end

      it 'takes the first listing town when no stock room can be reached' do
        room = stand_in(16_410, 'Ilithi', '[[Reach Forge, Eastern Foundry]]')
        allow(room).to receive(:find_nearest).and_return(nil)
        expect(DRCC.current_crafting_town).to eq('Shard')
      end

      it 'does not take an order number for a room id' do
        stand_in(5, 'Zoluren', '[[Some Road, Bend]]')
        expect(DRCC.current_crafting_town).to be_nil
      end

      it 'is nil in a room no town lists, and with no current room' do
        stand_in(1, 'Ilithi', '[[Reach Forge, Tunnel]]')
        expect(DRCC.current_crafting_town).to be_nil
        allow(Room).to receive(:current).and_return(nil)
        expect(DRCC.current_crafting_town).to be_nil
      end

      it 'gives the town the character is in to crafting_town with here' do
        stand_in(10_757, "Qi'Reshalia", '[[Forging Society, Foundry]]')
        expect(DRCC.crafting_town(settings, here: true)).to eq('Ratha')
        expect(DRCC.crafting_town(settings)).to eq('Shard')
      end
    end
  end

  describe '.crafting_hometown' do
    it 'prefers force_crafting_town when set' do
      settings = OpenStruct.new(force_crafting_town: 'Shard', hometown: 'Crossing')
      expect(DRCC.crafting_hometown(settings)).to eq('Shard')
    end

    it 'falls back to hometown when force_crafting_town is unset' do
      settings = OpenStruct.new(force_crafting_town: nil, hometown: 'Crossing')
      expect(DRCC.crafting_hometown(settings)).to eq('Crossing')
    end
  end

  describe '.use_private_forge?' do
    it 'is true when use_private_forge is set' do
      expect(DRCC.use_private_forge?(OpenStruct.new(use_private_forge: true))).to be true
    end

    it 'is true when the legacy forge_use_private_forge is set' do
      expect(DRCC.use_private_forge?(OpenStruct.new(forge_use_private_forge: true))).to be true
    end

    it 'is false (not nil) when neither is set' do
      expect(DRCC.use_private_forge?(OpenStruct.new)).to be false
    end
  end

  describe '.private_forge_cost' do
    it 'uses forge_private_forge_cost when present' do
      expect(DRCC.private_forge_cost(OpenStruct.new(forge_private_forge_cost: 12_345))).to eq(12_345)
    end

    it 'defaults to DEFAULT_PRIVATE_FORGE_COST (50_000)' do
      expect(DRCC::DEFAULT_PRIVATE_FORGE_COST).to eq(50_000)
      expect(DRCC.private_forge_cost(OpenStruct.new)).to eq(50_000)
    end
  end

  describe '.private_forge_room' do
    before do
      allow(DRCC).to receive(:get_data).with('crafting').and_return(
        'blacksmithing' => {
          'Shard'      => { 'private_forge' => 51_058 },
          'Riverhaven' => {}
        }
      )
    end

    it 'returns the room id for a town with a private forge' do
      expect(DRCC.private_forge_room('Shard')).to eq(51_058)
    end

    it 'returns nil for a town without one' do
      expect(DRCC.private_forge_room('Riverhaven')).to be_nil
    end
  end

  describe '.towns_with_private_forge' do
    it 'lists only blacksmithing towns that define a private forge' do
      allow(DRCC).to receive(:get_data).with('crafting').and_return(
        'blacksmithing' => {
          'Shard'      => { 'private_forge' => 51_058 },
          'Crossing'   => { 'private_forge' => 16_936 },
          'Riverhaven' => {}
        }
      )
      expect(DRCC.towns_with_private_forge).to contain_exactly('Shard', 'Crossing')
    end
  end

  describe '.go_to_private_forge' do
    # Reference the modules the way production resolves them (Lich::DragonRealms::*),
    # so stubs hit the same object whether or not the real commons are loaded by
    # other specs in the full-suite run.
    let(:money) { Lich::DragonRealms::DRCM }
    let(:travel) { Lich::DragonRealms::DRCT }
    let(:settings) { OpenStruct.new(hometown: 'Shard') }

    before do
      allow(DRCC).to receive(:private_forge_room).with('Shard').and_return(51_058)
      allow(DRCC).to receive(:private_forge_cost).and_return(50_000)
      allow(money).to receive(:ensure_copper_on_hand).and_return(true)
      allow(travel).to receive(:walk_to)
      allow(DRC).to receive(:bput)
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 51_058))
    end

    it 'returns false and does not spend when the town has no private forge' do
      allow(DRCC).to receive(:private_forge_room).with('Shard').and_return(nil)
      expect(money).not_to receive(:ensure_copper_on_hand)
      expect(DRCC.go_to_private_forge('Shard', settings)).to be false
    end

    it 'returns false and does not walk when funds cannot be secured' do
      allow(money).to receive(:ensure_copper_on_hand).and_return(false)
      expect(travel).not_to receive(:walk_to)
      expect(DRCC.go_to_private_forge('Shard', settings)).to be false
    end

    it 'walks to the forge and returns true on arrival without trying the door' do
      expect(travel).to receive(:walk_to).with(51_058)
      expect(DRC).not_to receive(:bput)
      expect(DRCC.go_to_private_forge('Shard', settings)).to be true
    end

    it 'tries the door when walk_to did not arrive, then confirms arrival' do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 999), OpenStruct.new(id: 51_058))
      expect(DRC).to receive(:bput).with('go door', any_args)
      expect(DRCC.go_to_private_forge('Shard', settings)).to be true
    end
  end

  # Lines from Saelia's Crossing private forge (notice #77841), 2026-11-01
  # and 2026-12-04.
  describe 'private forge rental' do
    let(:expires) { '[It will expire Thu Dec  3 23:34:47 ET 2026.]' }
    let(:renewed) { '[Your private forge rental has been extended until Thu Dec  3 23:34:47 ET 2026.]' }
    let(:no_coin) do
      'You reach to make your mark, signaling your intent to extend your forge rental.  The sentry blocks your path, ' \
        'shaking her head.  "Costs 25704 Kronars.  I ain\'t got no runners helpin\' me, so you gotta hoof it yerself."'
    end
    let(:sent) { [] }
    let(:matched) { [] }

    # The real bput's matching: String patterns as /pattern/i, lines read in
    # order until one matches, that match's text returned, '' when none does
    # (a timeout). Each argument is the lines one command gets, a String or
    # an Array. A leading options Hash is skipped.
    def game(*replies)
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        patterns = patterns.flatten.reject { |pattern| pattern.is_a?(Hash) }.map { |pattern| pattern.is_a?(Regexp) ? pattern : /#{pattern}/i }
        hit = Array(replies.shift).lazy.map { |line| patterns.lazy.map { |pattern| line.match(pattern) }.find(&:itself) }.find(&:itself)
        matched << (hit ? hit[0] : '')
        matched.last
      end
    end

    before do
      allow(Lich::Messaging).to receive(:msg)
      allow(DRCC).to receive(:waitrt?)
    end
    after { XMLData.room_title = '' }

    describe '.in_private_forge?' do
      it 'is true for a private forge title, as XMLData gives it' do
        XMLData.room_title = '[[Crossing Forging Society, A Private Forge]]'
        expect(DRCC.in_private_forge?).to be true
      end

      it 'is false elsewhere in the society, and with no title' do
        XMLData.room_title = '[[Crossing Forging Society, Supplies]]'
        expect(DRCC.in_private_forge?).to be false
        XMLData.room_title = nil
        expect(DRCC.in_private_forge?).to be false
      end
    end

    describe '.private_forge_rental_minutes_left' do
      it 'reads the notice as named and gives the minutes left in EST' do
        game(expires)
        expect(DRCC.private_forge_rental_minutes_left('#77841', now: Time.utc(2026, 12, 4, 4, 30, 47))).to eq(4)
        expect(sent).to eq(['read #77841'])
      end

      it 'reads "notice" by default' do
        game(expires)
        DRCC.private_forge_rental_minutes_left(now: Time.utc(2026, 12, 4, 4, 30, 47))
        expect(sent).to eq(['read notice'])
      end

      it 'is nil when there is no notice to read' do
        game('I could not find what you were referring to.')
        expect(DRCC.private_forge_rental_minutes_left('#77841')).to be_nil
        expect(matched).to eq(['I could not find'])
      end

      it 'reads past player speech quoting a missing-notice answer' do
        game(['Bob says, "I could not find it, What were you referring to?"', expires])
        expect(DRCC.private_forge_rental_minutes_left('#77841', now: Time.utc(2026, 12, 4, 4, 30, 47))).to eq(4)
      end

      # The repeated hour: "01:30 ET" on 2026-11-01 is 05:30 UTC (EDT) or
      # 06:30 UTC (EST). Read as the earlier, the count is never too high.
      it 'counts an expiry in the repeated November hour from its earlier reading' do
        game('[It will expire Sun Nov  1 01:30:00 ET 2026.]')
        expect(DRCC.private_forge_rental_minutes_left('#77841', now: Time.utc(2026, 11, 1, 5, 20))).to eq(10)
      end

      it 'counts from when the reply arrived, not from when READ was called' do
        allow(Time).to receive(:now).and_return(Time.utc(2026, 12, 4, 4, 29, 0))
        allow(DRC).to receive(:bput) do
          # bput waited out roundtime: the reply comes two minutes later.
          allow(Time).to receive(:now).and_return(Time.utc(2026, 12, 4, 4, 31, 0))
          expires
        end
        expect(DRCC.private_forge_rental_minutes_left('#77841')).to eq(3)
      end

      it 'is nil, and says so, when the time does not parse' do
        game('[It will expire sometime soon.]')
        expect(DRCC.private_forge_rental_minutes_left('#77841')).to be_nil
        expect(Lich::Messaging).to have_received(:msg).with('bold', /sometime soon/)
      end
    end

    describe '.private_forge_rental_expiry' do
      it 'takes EDT in summer and EST in winter' do
        expect(DRCC.private_forge_rental_expiry('Sat Jul  4 12:00:00 ET 2026')).to eq(Time.utc(2026, 7, 4, 16))
        expect(DRCC.private_forge_rental_expiry('Fri Dec  4 12:00:00 ET 2026')).to eq(Time.utc(2026, 12, 4, 17))
      end

      # 2026's clocks go back on Sunday November 1: an expiry after that, read
      # on the Saturday, is EST, not the EDT in force when it was read.
      it 'takes the offset at the expiry, not at the time it was read' do
        expect(DRCC.private_forge_rental_expiry('Sun Nov  1 12:00:00 ET 2026')).to eq(Time.utc(2026, 11, 1, 17))
        expect(DRCC.private_forge_rental_expiry('Sat Oct 31 12:00:00 ET 2026')).to eq(Time.utc(2026, 10, 31, 16))
      end

      it 'reads the repeated November hour as its earlier (EDT) time' do
        expect(DRCC.private_forge_rental_expiry('Sun Nov  1 01:30:00 ET 2026')).to eq(Time.utc(2026, 11, 1, 5, 30))
        expect(DRCC.private_forge_rental_expiry('Sun Nov  1 02:00:00 ET 2026')).to eq(Time.utc(2026, 11, 1, 7))
        expect(DRCC.private_forge_rental_expiry('Sun Nov  1 00:59:00 ET 2026')).to eq(Time.utc(2026, 11, 1, 4, 59))
      end

      it 'raises ArgumentError on a string that is not a time' do
        expect { DRCC.private_forge_rental_expiry('sometime soon') }.to raise_error(ArgumentError)
      end
    end

    describe '.renew_private_forge_rental' do
      it 'is :renewed on the extension line' do
        game(renewed)
        expect(DRCC.renew_private_forge_rental('#77841')).to eq(:renewed)
        expect(sent).to eq(['mark #77841'])
      end

      it 'is :no_coin when the sentry wants coin not on hand, or on the older answer' do
        game(no_coin)
        expect(DRCC.renew_private_forge_rental('#77841')).to eq(:no_coin)
        game("You don't have enough coins.")
        expect(DRCC.renew_private_forge_rental).to eq(:no_coin)
        expect(sent.last).to eq('mark notice')
      end

      it 'is :renewed when player speech quotes the refusals first' do
        game([%(Bob says, "You don't have enough, I could not find it."), renewed])
        expect(DRCC.renew_private_forge_rental('#77841')).to eq(:renewed)
      end

      it 'tells bput never to resend MARK' do
        game(renewed)
        DRCC.renew_private_forge_rental('#77841')
        expect(DRC).to have_received(:bput).with('mark #77841', { 'no_resend' => true }, any_args)
      end

      it 'is :no_notice when there is nothing to mark, :no_reply on a timeout' do
        game('What were you referring to?')
        expect(DRCC.renew_private_forge_rental('#77841')).to eq(:no_notice)
        game('')
        expect(DRCC.renew_private_forge_rental('#77841')).to eq(:no_reply)
      end
    end

    # The real DRC.bput over a model of the game stream, as in common_spec:
    # each send queues that send's lines, get? reads them, clear empties them.
    describe '.renew_private_forge_rental through the real bput' do
      let(:drc) { Lich::DragonRealms::DRC }
      let(:buffer) { [] }

      let(:first_lines) { ['...wait 1 seconds.', renewed] }

      before do
        lines_per_send = [first_lines, [renewed]]
        allow(drc).to receive(:clear) { buffer.clear }
        allow(drc).to receive(:put) do |message|
          sent << message
          buffer.concat(Array(lines_per_send[sent.size - 1]))
        end
        allow(drc).to receive(:get?) { buffer.shift }
        allow(drc).to receive(:pause) { sleep(0.001) }
        allow(drc).to receive(:waitrt?)
        allow(drc).to receive(:wait_out_roundtime).and_return([])
      end

      # The refusal answered another command; MARK was taken and paid. bput
      # would resend a command after it, and a second MARK pays again.
      ['...wait 1 seconds.', 'Sorry, you may only type ahead 1 command.', 'You are still stunned.'].each do |refusal|
        context "when #{refusal.inspect} for another command comes first" do
          let(:first_lines) { [refusal, renewed] }

          it 'sends MARK once' do
            expect(DRCC.renew_private_forge_rental('#77841')).to eq(:renewed)
            expect(sent).to eq(['mark #77841'])
          end
        end
      end
    end

    describe 'PRIVATE_FORGE_RENTAL_WARNING' do
      it 'matches the game warning, not a player repeating it' do
        warning = '[You have less than 5 minutes remaining.  If you wish to renew your rental, simply MARK NOTICE to signal the sentry.]'
        expect(DRCC::PRIVATE_FORGE_RENTAL_WARNING).to match(warning)
        expect(DRCC::PRIVATE_FORGE_RENTAL_WARNING).not_to match(%(Bob says, "#{warning}"))
      end
    end
  end

  describe '.recipe_lookup' do
    # Shapes and names are taken from base-recipes.yaml. 'a metal targe' is a
    # substring of 'a metal target shield', and 'a weighted staff' exists in
    # two disciplines with different volumes.
    let(:aventail) { { 'name' => 'a metal ring aventail', 'type' => 'armorsmithing', 'chapter' => 1, 'volume' => 5 } }
    let(:target_shield) { { 'name' => 'a metal target shield', 'type' => 'armorsmithing', 'chapter' => 5, 'volume' => 8 } }
    let(:targe) { { 'name' => 'a metal targe', 'type' => 'armorsmithing', 'chapter' => 5, 'volume' => 7 } }
    let(:pike) { { 'name' => 'a metal pike', 'type' => 'weaponsmithing', 'chapter' => 7, 'volume' => 16 } }
    let(:pike_staff) { { 'name' => 'a metal pike staff', 'type' => 'weaponsmithing', 'chapter' => 7, 'volume' => 18 } }
    let(:smith_staff) { { 'name' => 'a weighted staff', 'type' => 'weaponsmithing', 'chapter' => 8, 'volume' => 10 } }
    let(:shaping_staff) { { 'name' => 'a weighted staff', 'type' => 'shaping', 'chapter' => 9, 'volume' => 9 } }
    let(:recipes) { [aventail, target_shield, targe, pike, pike_staff, smith_staff, shaping_staff] }

    let(:menu_lines) { [] }
    let(:messages) { [] }

    before(:each) do
      allow(DRCC).to receive(:respond) { |line| menu_lines << line }
      allow(Lich::Messaging).to receive(:msg) { |_type, text, **_opts| messages << text }
    end

    def reprompts
      messages.grep(/is not on the list/)
    end

    # Stubs get with a finite list of input lines. recipe_lookup loops until
    # it accepts a number, so a stub that repeats its last value forever would
    # turn a regression into a hang; this raises instead once input runs out.
    # (The empty? check, not `shift || raise`, lets a literal nil be fed.)
    def feed_input(*lines)
      queue = lines.dup
      allow(DRCC).to receive(:get) do
        raise 'get called after input ran out' if queue.empty?

        queue.shift
      end
    end

    def hint
      messages.grep(/full name/)
    end

    context 'when no recipe matches' do
      it 'returns nil and says so without reading input' do
        expect(DRCC).not_to receive(:get)

        expect(DRCC.recipe_lookup(recipes, 'mithril anvil')).to be_nil
        expect(messages).to include('DRCC: No recipe in base-recipes.yaml matches mithril anvil')
      end
    end

    context 'when exactly one recipe matches' do
      it 'returns that recipe without reading input' do
        expect(DRCC).not_to receive(:get)

        expect(DRCC.recipe_lookup(recipes, 'pike staff')).to equal(pike_staff)
      end
    end

    context 'when the full name is given and other names contain it' do
      it 'returns the exact-name recipe without showing the menu' do
        expect(DRCC).not_to receive(:get)

        expect(DRCC.recipe_lookup(recipes, 'a metal pike')).to equal(pike)
        expect(menu_lines).to be_empty
      end

      it 'returns the exact-name recipe even when it is a substring of an earlier name' do
        expect(DRCC).not_to receive(:get)

        expect(DRCC.recipe_lookup(recipes, 'a metal targe')).to equal(targe)
      end
    end

    context 'when a partial name matches several recipes' do
      it 'lists the matches as a numbered menu in recipe order' do
        feed_input('1')

        DRCC.recipe_lookup(recipes, 'metal targ')

        expect(menu_lines).to eq(['    1: a metal target shield', '    2: a metal targe'])
        expect(hint.length).to eq(1)
      end

      it 'returns the first entry when 1 is chosen' do
        feed_input('1')

        expect(DRCC.recipe_lookup(recipes, 'metal targ')).to equal(target_shield)
      end

      it 'returns the recipe at the chosen position, not one whose name merely contains it' do
        feed_input('2')

        expect(DRCC.recipe_lookup(recipes, 'metal targ')).to equal(targe)
      end

      it 'matches the partial name case-insensitively' do
        feed_input('2')

        expect(DRCC.recipe_lookup(recipes, 'METAL PIKE')).to equal(pike_staff)
      end

      it 'accepts a choice surrounded by whitespace and a trailing newline' do
        feed_input("  2 \n")

        expect(DRCC.recipe_lookup(recipes, 'metal targ')).to equal(targe)
      end

      it 're-prompts on one past the end of the menu instead of returning an unrelated recipe' do
        feed_input('3', '2')

        expect(DRCC.recipe_lookup(recipes, 'metal targ')).to equal(targe)
        expect(DRCC).to have_received(:get).twice
        expect(reprompts).to eq(["DRCC: 3 is not on the list. Enter a number from 1 to 2 with #{$clean_lich_char}send #"])
      end

      it 're-prompts on a large number instead of returning the first recipe in the list' do
        feed_input('999', '1')

        expect(DRCC.recipe_lookup(recipes, 'metal pike')).to equal(pike)
        expect(reprompts.length).to eq(1)
      end

      it 're-prompts on 0 instead of returning the last menu entry' do
        feed_input('0', '1')

        expect(DRCC.recipe_lookup(recipes, 'metal targ')).to equal(target_shield)
        expect(reprompts).to eq(["DRCC: 0 is not on the list. Enter a number from 1 to 2 with #{$clean_lich_char}send #"])
      end

      it 're-prompts on a zero-padded zero' do
        feed_input('00', '2')

        expect(DRCC.recipe_lookup(recipes, 'metal targ')).to equal(targe)
        expect(reprompts.length).to eq(1)
      end

      it 'keeps re-prompting through several bad numbers' do
        feed_input('0', '3', '42', '2')

        expect(DRCC.recipe_lookup(recipes, 'metal targ')).to equal(targe)
        expect(reprompts.length).to eq(3)
      end

      it 'accepts the last entry exactly at the upper bound' do
        feed_input('2')

        expect(DRCC.recipe_lookup(recipes, 'metal pike')).to equal(pike_staff)
        expect(reprompts).to be_empty
      end

      it 'silently skips lines that are not a bare number, then takes the next valid choice' do
        feed_input('abc', '', 'an unrelated line', '2x', '-1', '+1', '1.5', '2')

        expect(DRCC.recipe_lookup(recipes, 'metal targ')).to equal(targe)
        expect(DRCC).to have_received(:get).exactly(8).times
        expect(reprompts).to be_empty
      end

      it 'skips a nil line (a read that returned nothing) instead of raising' do
        feed_input(nil, '2')

        expect(DRCC.recipe_lookup(recipes, 'metal targ')).to equal(targe)
        expect(DRCC).to have_received(:get).twice
        expect(reprompts).to be_empty
      end

      it 'never returns nil once the menu is shown' do
        feed_input('0', '7', 'x', '1')

        result = DRCC.recipe_lookup(recipes, 'metal targ')
        expect(result).not_to be_nil
        expect(result['volume']).to eq(8)
      end
    end

    context 'when two recipes share the same name' do
      it 'labels the duplicate names with their type and chapter' do
        feed_input('1')

        DRCC.recipe_lookup(recipes, 'a weighted staff')

        expect(menu_lines).to eq(['    1: a weighted staff (weaponsmithing, chapter 8)',
                                  '    2: a weighted staff (shaping, chapter 9)'])
      end

      it 'does not suggest typing the full name when the full name was typed' do
        feed_input('1')

        DRCC.recipe_lookup(recipes, 'a weighted staff')

        expect(hint).to be_empty
        expect(messages).to include("DRCC: Please select desired recipe #{$clean_lich_char}send #")
      end

      it 'does not suggest the full name when the typed duplicate full name is also part of a unique name' do
        # Synthetic recipe: no name in base-recipes.yaml contains a duplicated
        # name, but the menu then lists a unique name and only the typed-name
        # check keeps the hint away.
        staff_sling = { 'name' => 'a weighted staff sling', 'type' => 'shaping', 'chapter' => 9, 'volume' => 3 }
        feed_input('1')

        DRCC.recipe_lookup(recipes + [staff_sling], 'a weighted staff')

        expect(menu_lines.length).to eq(3)
        expect(hint).to be_empty
      end

      it 'does not suggest the full name when every listed name is a duplicate' do
        feed_input('1')

        DRCC.recipe_lookup(recipes, 'weighted staff')

        expect(hint).to be_empty
        expect(menu_lines.length).to eq(2)
      end

      it 'still suggests the full name when a partial name also lists a unique name' do
        feed_input('1')

        DRCC.recipe_lookup(recipes, 'staff')

        expect(hint.length).to eq(1)
        expect(menu_lines.length).to eq(3)
      end

      it 'returns the second recipe when the second entry is chosen' do
        feed_input('2')

        expect(DRCC.recipe_lookup(recipes, 'a weighted staff')).to equal(shaping_staff)
      end

      it 'labels only the duplicated names when the menu also has unique names' do
        feed_input('3')

        result = DRCC.recipe_lookup(recipes, 'staff')

        expect(menu_lines).to eq(['    1: a metal pike staff',
                                  '    2: a weighted staff (weaponsmithing, chapter 8)',
                                  '    3: a weighted staff (shaping, chapter 9)'])
        expect(result).to equal(shaping_staff)
      end
    end

    # Synthetic data: base-recipes.yaml has no two recipes sharing a name,
    # type and chapter, but nothing in the data format prevents it.
    context 'when two recipes share the same name, type and chapter' do
      let(:short_staff) { { 'name' => 'a weighted staff', 'type' => 'shaping', 'chapter' => 9, 'volume' => 6 } }

      it 'adds the volume so the two menu lines differ' do
        feed_input('3')

        result = DRCC.recipe_lookup(recipes + [short_staff], 'a weighted staff')

        expect(menu_lines).to eq(['    1: a weighted staff (weaponsmithing, chapter 8)',
                                  '    2: a weighted staff (shaping, chapter 9, volume 9)',
                                  '    3: a weighted staff (shaping, chapter 9, volume 6)'])
        expect(result).to equal(short_staff)
      end

      it 'leaves out the volume when an entry has none' do
        no_volume = { 'name' => 'a weighted staff', 'type' => 'shaping', 'chapter' => 9 }
        feed_input('3')

        result = DRCC.recipe_lookup(recipes + [no_volume], 'a weighted staff')

        expect(menu_lines).to eq(['    1: a weighted staff (weaponsmithing, chapter 8)',
                                  '    2: a weighted staff (shaping, chapter 9, volume 9)',
                                  '    3: a weighted staff (shaping, chapter 9)'])
        expect(result).to equal(no_volume)
      end
    end

    # Synthetic data: an entry duplicated in full (name, type, chapter and
    # volume) would otherwise give two identical menu lines.
    context 'when two recipes share the name, type, chapter and volume' do
      let(:dup_staff) { { 'name' => 'a weighted staff', 'type' => 'shaping', 'chapter' => 9, 'volume' => 9 } }

      it 'numbers the identical entries so every menu line differs' do
        feed_input('3')

        result = DRCC.recipe_lookup(recipes + [dup_staff], 'a weighted staff')

        expect(menu_lines).to eq(['    1: a weighted staff (weaponsmithing, chapter 8)',
                                  '    2: a weighted staff (shaping, chapter 9, volume 9, entry 1 of 2)',
                                  '    3: a weighted staff (shaping, chapter 9, volume 9, entry 2 of 2)'])
        expect(menu_lines.uniq.length).to eq(3)
        expect(result).to equal(dup_staff)
      end

      it 'numbers identical entries that have no volume' do
        bare_a = { 'name' => 'a weighted staff', 'type' => 'shaping', 'chapter' => 9 }
        bare_b = { 'name' => 'a weighted staff', 'type' => 'shaping', 'chapter' => 9 }
        feed_input('3')

        result = DRCC.recipe_lookup([smith_staff, bare_a, bare_b], 'a weighted staff')

        expect(menu_lines).to eq(['    1: a weighted staff (weaponsmithing, chapter 8)',
                                  '    2: a weighted staff (shaping, chapter 9, entry 1 of 2)',
                                  '    3: a weighted staff (shaping, chapter 9, entry 2 of 2)'])
        expect(result).to equal(bare_b)
      end
    end

    context 'menu helpers' do
      it 'keeps them off the public DRCC interface' do
        expect(DRCC).not_to respond_to(:recipe_menu_labels)
        expect(DRCC).not_to respond_to(:recipe_menu_choice)
        expect { DRCC.recipe_menu_choice(1) }.to raise_error(NoMethodError, /private method/)
      end
    end
  end

  describe '.find_recipe' do
    context 'when the character is too distracted to turn the book (in combat)' do
      it 'halts the script instead of falling through to read the book' do
        allow(DRC).to receive(:bput).with(/^turn my book to chapter/, any_args)
                                    .and_return('You are too distracted to be doing that right now')
        # The read should never be reached once we halt.
        expect(DRC).not_to receive(:bput).with(/^read my/, any_args)

        expect { DRCC.find_recipe(1, 'a shield') }.to raise_error(SystemExit)
      end
    end
  end

  describe '.find_recipe2' do
    context 'when the character is too distracted to turn the book (in combat)' do
      it 'halts the script instead of falling through to read the book' do
        allow(DRC).to receive(:bput).with(/^turn my book to chapter/, any_args)
                                    .and_return('You are too distracted to be doing that right now')
        expect(DRC).not_to receive(:bput).with(/^read my/, any_args)

        expect { DRCC.find_recipe2(1, 'a shield') }.to raise_error(SystemExit)
      end
    end

    context 'when the chapter lists the recipe' do
      let(:sent) { [] }

      before do
        allow(DRC).to receive(:bput) do |command, *_patterns|
          sent << command
          case command
          when /to chapter/ then 'You turn your book to chapter 4, entitled "Shields".'
          when /^read/ then 'Page 18: a metal shield'
          when /to page/ then 'You turn your book to page 18, instructions for crafting a metal shield.'
          when /^study/ then 'Roundtime: 10 sec.'
          end
        end
      end

      it 'turns to the page the list gives, studies it and returns the STUDY reply' do
        expect(DRCC.find_recipe2(4, 'a metal shield')).to eq('Roundtime: 10 sec.')
        expect(sent).to eq(['turn my book to chapter 4', 'read my book', 'turn my book to page 18', 'study my book'])
        expect(Lich::Messaging.messages).to be_empty
      end
    end

    context 'when the chapter lists no such recipe' do
      let(:sent) { [] }

      def stub_read(reply)
        allow(DRC).to receive(:bput) do |command, *_patterns|
          sent << command
          command.start_with?('read') ? reply : 'You turn your book to chapter 4, entitled "Shields".'
        end
      end

      it 'returns nil without a page turn or STUDY when the read times out' do
        stub_read('')

        expect(DRCC.find_recipe2(4, 'a flying carpet')).to be_nil
        expect(sent).to eq(['turn my book to chapter 4', 'read my book'])
      end

      it 'returns nil when the reply names a page for another recipe' do
        stub_read('Page 3: a metal targe')

        expect(DRCC.find_recipe2(4, 'a flying carpet')).to be_nil
        expect(sent).not_to include(a_string_matching(/to page|^study/))
      end

      it 'tells the user which chapter lists no such recipe' do
        stub_read('')

        DRCC.find_recipe2(4, 'a flying carpet')

        expect(Lich::Messaging.messages.map { |m| m[:message] })
          .to eq(["DRCC: Chapter 4 of the book doesn't list 'a flying carpet'."])
      end

      it 'turns the master book to its discipline first, then stops the same way' do
        stub_read('')

        expect(DRCC.find_recipe2(4, 'a flying carpet', 'book', 'weaponsmithing')).to be_nil
        expect(sent).to eq(['turn my book to discipline weaponsmithing', 'turn my book to chapter 4', 'read my book'])
      end
    end
  end

  # 2026-12-22 player log: forge got the book by id, then sent `turn my book
  # to chapter 4`, `read my book`, `turn my book to page 16` and `study my
  # book`.
  describe 'the recipe book by id' do
    let(:sent) { [] }

    before do
      allow(DRC).to receive(:bput) do |command, *|
        sent << command
        case command
        when /to chapter/ then 'You turn your book to chapter 4'
        when /\Aread / then 'Page 16: a metal mallet'
        else ''
        end
      end
    end

    it 'turns, reads and studies the book in hand by its id in find_recipe2' do
      allow(DRCI).to receive(:held_id).with('book').and_return('103206127')

      DRCC.find_recipe2(4, 'a metal mallet')

      expect(sent).to eq(['turn #103206127 to chapter 4', 'read #103206127', 'turn #103206127 to page 16', 'study #103206127'])
    end

    it 'turns the master book to its discipline by id too' do
      allow(DRCI).to receive(:held_id).with('master forging book').and_return('7')

      DRCC.find_recipe2(4, 'a metal mallet', 'master forging book', 'weaponsmithing')

      expect(sent.first).to eq('turn #7 to discipline weaponsmithing')
      expect(sent.drop(1)).to all(include('#7'))
    end

    it 'names the book "my <book>", as before, when it is not in hand' do
      allow(DRCI).to receive(:held_id).and_return(nil)

      DRCC.find_recipe2(4, 'a metal mallet', 'master forging book')

      expect(sent).to eq(['turn my master forging book to chapter 4', 'read my master forging book', 'turn my master forging book to page 16', 'study my master forging book'])
    end

    it 'turns and reads the book in hand by its id in find_recipe' do
      allow(DRCI).to receive(:held_id).with('book').and_return('103206127')

      expect(DRCC.find_recipe(4, 'a metal mallet')).to eq('16')
      expect(sent).to eq(['turn #103206127 to chapter 4', 'read #103206127'])
    end
  end

  describe '.empty_crucible?' do
    # Reference the modules the way production resolves them, so the stubs hit
    # the same objects whether or not the real commons are loaded.
    let(:common) { Lich::DragonRealms::DRC }
    let(:items) { Lich::DragonRealms::DRCI }
    let(:sent) { [] }
    let(:look_replies) { [] }
    # Nouns whose GET from the crucible fails (get_item_unsafe returns false).
    let(:stuck) { [] }
    let(:empty) { 'There is nothing in there.' }
    let(:molten) { 'In the large crucible you see some molten bronze.' }
    let(:nugget) { 'In the large crucible you see a bronze nugget.' }

    before(:each) do
      # Same contract as the real DRC.bput: String patterns become /pattern/i and
      # the matched text (not the whole line) is returned. The last reply repeats.
      allow(common).to receive(:bput) do |command, *patterns|
        sent << command
        next 'You tap a large crucible' if command == 'tap crucible'

        line = look_replies.length > 1 ? look_replies.shift : look_replies.first
        match = patterns.flatten.lazy.map { |p| line.match(p.is_a?(Regexp) ? p : /#{p}/i) }.find(&:itself)
        match ? match.to_a.first : ''
      end
      allow(DRCC).to receive(:fput) { |command| sent << command }
      allow(items).to receive(:get_item_unsafe) do |item, container|
        sent << "get #{item} from #{container}"
        !stuck.include?(item)
      end
      allow(items).to receive(:dispose_trash) { |item| sent << "dispose #{item}" }
      allow(items).to receive(:in_hands?) { |item| held.include?(item) }
    end

    # Nouns the player is already holding (DRCI.in_hands? returns true).
    let(:held) { [] }

    it 'returns true for an empty crucible' do
      look_replies << empty
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc'])
    end

    it 'returns false when there is no crucible' do
      look_replies << 'I could not find what you were referring to.'
      expect(DRCC.empty_crucible?).to be(false)
      expect(sent).to eq(['look in cruc'])
    end

    it 'returns false without retrying when the look times out' do
      look_replies << 'Something unrelated scrolls by.'
      expect(DRCC.empty_crucible?).to be(false)
      expect(sent).to eq(['look in cruc'])
    end

    it 'tilts molten metal out instead of trying to pick it up' do
      look_replies.push(molten, empty)
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc', 'tilt crucible', 'tilt crucible', 'look in cruc'])
    end

    it 'tilts the metal first, then clears the clutter left behind' do
      look_replies.push('In the large crucible you see some molten bronze and a bronze nugget.', nugget, empty)
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc', 'tilt crucible', 'tilt crucible',
                          'look in cruc', 'get nugget from crucible', 'dispose nugget',
                          'look in cruc'])
    end

    it 'gets and disposes of solid clutter' do
      look_replies.push(nugget, empty)
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc', 'get nugget from crucible', 'dispose nugget', 'look in cruc'])
    end

    it 'returns true when the crucible empties on the last allowed pass' do
      look_replies.push(molten, molten, molten, empty)
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent.count('tilt crucible')).to eq(6)
      expect(sent.count('look in cruc')).to eq(4)
      expect(Lich::Messaging.messages).to be_empty
    end

    it 'gives up after 3 passes when the molten metal stays' do
      look_replies << molten
      expect(DRCC.empty_crucible?).to be(false)
      expect(sent.count('tilt crucible')).to eq(6)
      expect(sent.count('look in cruc')).to eq(4)
      expect(sent.grep(/^get /)).to be_empty
      expect(Lich::Messaging.messages.last).to include(type: 'bold')
      expect(Lich::Messaging.messages.last[:message]).to include('still not empty after 3 attempts to tilt or clear it')
    end

    it 'gives up after 3 passes when the clutter cannot be removed' do
      look_replies << nugget
      stuck << 'nugget'
      expect(DRCC.empty_crucible?).to be(false)
      expect(sent.count('get nugget from crucible')).to eq(3)
      expect(sent.count('look in cruc')).to eq(4)
      expect(Lich::Messaging.messages.last[:message]).to include('still not empty after 3 attempts to tilt or clear it')
    end

    it 'counts a tilt and the clears after it against the same 3-pass budget' do
      look_replies.push(molten, nugget)
      stuck << 'nugget'
      expect(DRCC.empty_crucible?).to be(false)
      expect(sent).to eq(['look in cruc', 'tilt crucible', 'tilt crucible',
                          'look in cruc', 'get nugget from crucible',
                          'look in cruc', 'get nugget from crucible',
                          'look in cruc'])
      expect(Lich::Messaging.messages.last).to include(type: 'bold')
      expect(Lich::Messaging.messages.last[:message]).to include('still not empty after 3 attempts to tilt or clear it')
    end

    it 'does not dispose of clutter it failed to pick up from the crucible' do
      look_replies.push(nugget, empty)
      stuck << 'nugget'
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc', 'get nugget from crucible', 'look in cruc'])
      expect(items).not_to have_received(:dispose_trash)
    end

    it 'disposes only of the clutter items it picked up' do
      look_replies.push('In the large crucible you see a bronze nugget and a granite rock.', empty)
      stuck << 'rock'
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc', 'get nugget from crucible', 'dispose nugget',
                          'get rock from crucible', 'look in cruc'])
    end

    it 'tilts molten metal listed after solid clutter instead of picking it up' do
      look_replies.push('In the large crucible you see a bronze nugget and some molten bronze.', nugget, empty)
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc', 'tilt crucible', 'tilt crucible',
                          'look in cruc', 'get nugget from crucible', 'dispose nugget',
                          'look in cruc'])
    end

    it 'tilts molten metal listed without an article' do
      look_replies.push('In the large crucible you see molten bronze.', empty)
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc', 'tilt crucible', 'tilt crucible', 'look in cruc'])
    end

    it 'skips an entry with no noun to pick up and gives up after one look' do
      # The real DRC.get_noun returns nil for a name that does not end in a
      # word (see common_spec.rb); the spec_helper stub never does.
      allow(common).to receive(:get_noun).with('a 5').and_return(nil)
      look_replies << 'In the large crucible you see a 5.'
      expect(DRCC.empty_crucible?).to be(false)
      expect(sent).to eq(['look in cruc'])
      expect(items).not_to have_received(:in_hands?)
      expect(items).not_to have_received(:get_item_unsafe)
    end

    it 'tilts molten metal anywhere in a comma-separated list' do
      look_replies.push('In the large crucible you see a bronze nugget, some molten iron and a granite rock.', empty)
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc', 'tilt crucible', 'tilt crucible', 'look in cruc'])
    end

    [
      'a bronze nugget, molten iron and a granite rock',
      'a bronze nugget and molten iron',
      'a bronze nugget, a granite rock, and molten iron'
    ].each do |list|
      it "tilts bare molten metal that is not first in the list: #{list}" do
        look_replies.push("In the large crucible you see #{list}.", empty)
        expect(DRCC.empty_crucible?).to be(true)
        expect(sent).to eq(['look in cruc', 'tilt crucible', 'tilt crucible', 'look in cruc'])
      end
    end

    it 'does not split a solid item at a molten-hued word after and' do
      look_replies.push('In the large crucible you see a bronze nugget and molten-hued ingot.', empty)
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc', 'get ingot from crucible', 'dispose ingot', 'look in cruc'])
    end

    it 'clears the entry glued to a molten-hued item on the next pass' do
      look_replies.push('In the large crucible you see a bronze nugget and molten-hued ingot.',
                        'In the large crucible you see a bronze nugget.', empty)
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc', 'get ingot from crucible', 'dispose ingot',
                          'look in cruc', 'get nugget from crucible', 'dispose nugget',
                          'look in cruc'])
    end

    it 'picks up a solid item whose description only contains the word molten' do
      look_replies.push('In the large crucible you see a nugget of once-molten bronze.', empty)
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc', 'get bronze from crucible', 'dispose bronze', 'look in cruc'])
    end

    %w[wand band stand].each do |noun|
      it "tilts molten metal listed after a #{noun}" do
        look_replies.push("In the large crucible you see a gold #{noun} and some molten bronze.", empty)
        expect(DRCC.empty_crucible?).to be(true)
        expect(sent).to eq(['look in cruc', 'tilt crucible', 'tilt crucible', 'look in cruc'])
      end
    end

    it 'tilts molten metal at the end of a list with a serial comma' do
      look_replies.push('In the large crucible you see a bronze nugget, a granite rock, and some molten iron.', empty)
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc', 'tilt crucible', 'tilt crucible', 'look in cruc'])
    end

    it 'picks up every item of a serial-comma list by its own noun' do
      look_replies.push('In the large crucible you see a bronze nugget, a granite rock, and a steel bar.', empty)
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc', 'get nugget from crucible', 'dispose nugget',
                          'get rock from crucible', 'dispose rock',
                          'get bar from crucible', 'dispose bar', 'look in cruc'])
    end

    it 'does not cut a noun ending in "and" when splitting the list' do
      look_replies.push('In the large crucible you see a gold wand and a steel bar.', empty)
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc', 'get wand from crucible', 'dispose wand',
                          'get bar from crucible', 'dispose bar', 'look in cruc'])
    end

    it 'picks up a solid item whose adjective starts with molten' do
      look_replies.push('In the large crucible you see a nugget and a molten-hued ingot.', empty)
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc', 'get nugget from crucible', 'dispose nugget',
                          'get ingot from crucible', 'dispose ingot', 'look in cruc'])
    end

    it 'leaves clutter alone when the player already holds an item with that noun' do
      look_replies << 'In the large crucible you see a steel bar.'
      held << 'bar'
      expect(DRCC.empty_crucible?).to be(false)
      expect(sent).to eq(['look in cruc'])
      expect(items).not_to have_received(:get_item_unsafe)
      expect(items).not_to have_received(:dispose_trash)
      expect(Lich::Messaging.messages.last).to include(type: 'bold')
      expect(Lich::Messaging.messages.last[:message]).to include('Not clearing the bar')
    end

    it 'clears the other clutter, then gives up on the held noun without more passes' do
      look_replies.push('In the large crucible you see a steel bar and a bronze nugget.',
                        'In the large crucible you see a steel bar.')
      held << 'bar'
      expect(DRCC.empty_crucible?).to be(false)
      expect(sent).to eq(['look in cruc', 'get nugget from crucible', 'dispose nugget', 'look in cruc'])
    end

    it 'prints the held-noun message once, not again on the next pass' do
      look_replies.push('In the large crucible you see a steel bar and a bronze nugget.',
                        'In the large crucible you see a steel bar.')
      held << 'bar'
      expect(DRCC.empty_crucible?).to be(false)
      held_messages = Lich::Messaging.messages.select { |m| m[:message].include?('Not clearing the bar') }
      expect(held_messages.length).to eq(1)
    end

    it 'prints the held-noun message once when two entries share the held noun' do
      look_replies << 'In the large crucible you see a steel bar and an iron bar.'
      held << 'bar'
      expect(DRCC.empty_crucible?).to be(false)
      held_messages = Lich::Messaging.messages.select { |m| m[:message].include?('Not clearing the bar') }
      expect(held_messages.length).to eq(1)
      expect(sent).to eq(['look in cruc'])
    end

    it 'prints the held-noun message on a later pass when it first shows up there' do
      look_replies.push(molten, 'In the large crucible you see a steel bar.')
      held << 'bar'
      expect(DRCC.empty_crucible?).to be(false)
      expect(sent).to eq(['look in cruc', 'tilt crucible', 'tilt crucible', 'look in cruc'])
      held_messages = Lich::Messaging.messages.select { |m| m[:message].include?('Not clearing the bar') }
      expect(held_messages.length).to eq(1)
    end

    it 'prints one held-noun message per distinct noun' do
      look_replies << 'In the large crucible you see a steel bar and a bronze nugget.'
      held.push('bar', 'nugget')
      expect(DRCC.empty_crucible?).to be(false)
      held_messages = Lich::Messaging.messages.map { |m| m[:message] }.grep(/Not clearing the/)
      expect(held_messages).to eq(['DRCC: Not clearing the bar from the crucible while you are holding something that matches it.',
                                   'DRCC: Not clearing the nugget from the crucible while you are holding something that matches it.'])
    end

    it 'still tilts molten metal while holding an item with the same noun' do
      look_replies.push(molten, empty)
      held << 'bronze'
      expect(DRCC.empty_crucible?).to be(true)
      expect(sent).to eq(['look in cruc', 'tilt crucible', 'tilt crucible', 'look in cruc'])
    end

    it 'lets find_empty_crucible move on from a crucible that will not empty' do
      look_replies << molten
      travel = Lich::DragonRealms::DRCT
      allow(DRCC).to receive(:get_data).with('crafting').and_return(
        'blacksmithing' => { 'Crossing' => { 'crucibles' => [1, 2], 'idle-room' => 3 } }
      )
      allow(Lich::DragonRealms::DRRoom).to receive(:pcs).and_return([])
      allow(Lich::DragonRealms::DRRoom).to receive(:group_members).and_return([])
      allow(DRCC).to receive(:clean_anvil?)
      predicate_results = []
      allow(travel).to receive(:find_sorted_empty_room) do |_rooms, _idle, predicate|
        predicate_results << predicate.call
      end
      DRCC.find_empty_crucible('Crossing')

      expect(predicate_results).to eq([false])
      expect(sent.first).to eq('tap crucible')
      expect(sent.count('look in cruc')).to eq(8)
    end
  end

  describe '.get_crafting_item' do
    # Reference the modules the way production resolves them, so the stubs hit
    # the same objects whether or not other specs load the real commons.
    let(:drc) { Lich::DragonRealms::DRC }
    let(:drci) { Lich::DragonRealms::DRCI }
    let(:drct) { Lich::DragonRealms::DRCT }
    let(:belt) { { 'name' => 'toolbelt', 'items' => ['mallet'] } }

    # Replies by reply class, worded as the GET/UNTIE patterns match them.
    let(:got) { 'You get' }
    let(:heavy) { "can't quite lift it" }
    let(:no_free_hand) { 'You need a free hand' }
    let(:not_found) { 'What were you' }
    let(:tied) { 'You should untie' }
    let(:untied) { 'You untie' }
    let(:untie_what) { 'Untie what' }
    let(:wounded) { 'Your wounds hinder your ability to do that' }
    let(:pickup) { 'You pick up' }
    let(:already) { 'You are already' }

    let(:sent) { [] }

    # Feeds +replies+ to bput in order, recording each command; the last reply
    # repeats, as a stuck game state would. Like the real bput, it returns the
    # text matched by the first pattern (in argument order) that matches the
    # reply, or '' when none does, so a pattern missing from a bput call shows
    # up as a timeout instead of passing unnoticed.
    def reply_with(*replies)
      queue = replies.dup
      allow(drc).to receive(:bput) do |command, *patterns|
        sent << command
        bput_result(queue.size > 1 ? queue.shift : queue.first, patterns)
      end
    end

    def bput_result(reply, patterns)
      patterns.flatten.map { |pattern| reply.match(pattern) }.compact.first.to_a.first || ''
    end

    # An exit that escapes an example ends rspec early with status 0, which
    # would hide every later failure. Turn it into a failure of the example.
    around(:each) do |example|
      example.run
    rescue SystemExit
      raise 'get_crafting_item stopped the script where the example expected it to continue'
    end

    # The real GameObj hands, as the XML parser sets them; an empty hand is
    # its placeholder (id nil, name 'Empty'). DRCI.held_ids and held_id read
    # them; a timed-out GET or untie counts only a hand id not held before.
    let(:mallet) { ['4100001', 'mallet', 'wooden mallet'] }

    def hands(right: nil, left: nil)
      Lich::Common::GameObj.new_right_hand(*(right || [nil, nil, 'Empty']))
      Lich::Common::GameObj.new_left_hand(*(left || [nil, nil, 'Empty']))
    end

    before(:each) do
      hands
      allow(drc).to receive(:beep)
      allow(drc).to receive(:wait_for_script_to_complete)
      allow(drct).to receive(:walk_to)
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 1234))
      allow(Lich::Messaging).to receive(:msg)
      allow(drci).to receive(:in_hands?).and_return(false)
    end

    after(:each) { hands }

    context 'when the GET succeeds' do
      ['You get', 'You pick up', 'You are already'].each do |reply|
        it "returns true for #{reply.inspect}" do
          reply_with(reply)
          expect(DRCC.get_crafting_item('mallet', 'backpack', ['mallet'], nil)).to be true
          expect(sent).to eq(['get my mallet from my backpack'])
        end
      end
    end

    # Both not-found replies, so dropping either pattern from the GET fails here.
    ['What do you', 'What were you'].each do |reply|
      context "when the item cannot be found (\"#{reply}\") and skip_exit is false (default)" do
        it 'halts the script instead of continuing' do
          reply_with(reply)

          expect { DRCC.get_crafting_item('mallet', 'backpack', nil, nil) }.to raise_error(SystemExit)
          expect(drc).to have_received(:beep)
        end
      end

      context "when the item cannot be found (\"#{reply}\") and skip_exit is true" do
        it 'returns false without halting the script' do
          reply_with(reply)

          result = nil
          expect { result = DRCC.get_crafting_item('mallet', 'backpack', nil, nil, true) }.not_to raise_error
          expect(result).to be false
          expect(Lich::Messaging).to have_received(:msg).with('bold', 'DRCC: You seem to be missing: mallet')
          expect(Lich::Messaging).not_to have_received(:msg).with('bold', /Stopping script/)
        end
      end
    end

    context 'when the item is already in hand after the retry pause' do
      it 'returns true without halting, even when skip_exit is false' do
        reply_with(not_found)
        allow(drci).to receive(:in_hands?).with('mallet').and_return(true)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, nil)).to be true
        expect(drc).not_to have_received(:beep)
      end
    end

    context 'when the game says it "can\'t quite lift it"' do
      it 'stops the script after one GET when skip_exit is false' do
        reply_with(heavy)

        expect { DRCC.get_crafting_item('bronze ingot', 'backpack', ['bronze ingot'], nil) }.to raise_error(SystemExit)
        expect(sent).to eq(['get my bronze ingot from my backpack'])
        expect(drc).to have_received(:beep)
        expect(Lich::Messaging).to have_received(:msg).with('bold', "DRCC: You can't quite lift: bronze ingot")
        expect(Lich::Messaging).to have_received(:msg).with('bold', /Stopping script/)
      end

      it 'returns false after one GET when skip_exit is true' do
        reply_with(heavy)

        expect(DRCC.get_crafting_item('bronze ingot', 'backpack', ['bronze ingot'], nil, true)).to be false
        expect(sent).to eq(['get my bronze ingot from my backpack'])
        expect(Lich::Messaging).not_to have_received(:msg).with('bold', /Stopping script/)
      end

      it 'does not GET again even when the next reply would succeed' do
        reply_with(heavy, got)

        expect(DRCC.get_crafting_item('bronze ingot', 'backpack', ['bronze ingot'], nil, true)).to be false
        expect(sent.size).to eq(1)
      end
    end

    # Both hands full, e.g. an item a previous run left held. Without the
    # pattern the GET waited out bput's 15 s timeout and returned false
    # silently, and the caller failed later with a misleading message.
    context 'when the game says "You need a free hand"' do
      it 'stops the script after one GET when skip_exit is false' do
        reply_with(no_free_hand)

        expect { DRCC.get_crafting_item('burlap cloth', 'backpack', nil, nil) }.to raise_error(SystemExit)
        expect(sent).to eq(['get my burlap cloth'])
        expect(drc).to have_received(:beep)
        expect(Lich::Messaging).to have_received(:msg).with('bold', 'DRCC: No free hand to get: burlap cloth')
        expect(Lich::Messaging).to have_received(:msg).with('bold', /Stopping script/)
      end

      it 'returns false after one GET when skip_exit is true' do
        reply_with(no_free_hand)

        expect(DRCC.get_crafting_item('burlap cloth', 'backpack', nil, nil, true)).to be false
        expect(sent).to eq(['get my burlap cloth'])
        expect(Lich::Messaging).to have_received(:msg).with('bold', 'DRCC: No free hand to get: burlap cloth')
        expect(Lich::Messaging).not_to have_received(:msg).with('bold', /Stopping script/)
      end

      it 'does not GET again even when the next reply would succeed' do
        reply_with(no_free_hand, got)

        expect(DRCC.get_crafting_item('burlap cloth', 'backpack', nil, nil, true)).to be false
        expect(sent.size).to eq(1)
      end
    end

    context 'when the item is on the crafting belt' do
      it 'returns true after the untie, without a GET' do
        reply_with(untied)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, belt)).to be true
        expect(sent).to eq(['untie my mallet from my toolbelt'])
      end

      it 'returns true without a GET when the belt untie says it is already in hand' do
        reply_with('You are already', got)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, belt)).to be true
        expect(sent).to eq(['untie my mallet from my toolbelt'])
      end

      it 'falls back to GET when the belt untie times out' do
        reply_with('', got)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, belt)).to be true
        expect(sent).to eq(['untie my mallet from my toolbelt', 'get my mallet'])
        expect(drci).not_to have_received(:in_hands?)
      end

      it 'falls back to GET when the belt untie finds nothing' do
        reply_with(untie_what, got)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, belt)).to be true
        expect(sent).to eq(['untie my mallet from my toolbelt', 'get my mallet'])
      end

      it 'visits safe-room once when wounds hinder, then unties again' do
        reply_with(wounded, untied)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, belt)).to be true
        expect(drc).to have_received(:wait_for_script_to_complete).with('safe-room', ['force']).once
        expect(drct).to have_received(:walk_to).with(1234).once
        expect(sent).to eq(['untie my mallet from my toolbelt'] * 2)
      end

      it 'returns false after one safe-room trip when wounds persist and skip_exit is true' do
        reply_with(wounded)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, belt, true)).to be false
        expect(drc).to have_received(:wait_for_script_to_complete).once
        expect(sent).to eq(['untie my mallet from my toolbelt'] * 2)
        expect(Lich::Messaging).to have_received(:msg).with('bold', 'DRCC: Your wounds still hinder untying: mallet')
      end

      it 'stops the script after one safe-room trip when wounds persist and skip_exit is false' do
        reply_with(wounded)

        expect { DRCC.get_crafting_item('mallet', 'backpack', nil, belt) }.to raise_error(SystemExit)
        expect(drc).to have_received(:wait_for_script_to_complete).once
      end

      it 'returns true without stopping when wounds persist but the item is in hand' do
        reply_with(wounded)
        allow(drci).to receive(:in_hands?).with('mallet').and_return(true)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, belt)).to be true
        expect(drc).to have_received(:wait_for_script_to_complete).once
        expect(sent).to eq(['untie my mallet from my toolbelt'] * 2)
        expect(drc).not_to have_received(:beep)
      end

      it 'keeps skip_exit after the safe-room trip when the item then is missing' do
        reply_with(wounded, untie_what, not_found)

        result = nil
        expect { result = DRCC.get_crafting_item('mallet', 'backpack', nil, belt, true) }.not_to raise_error
        expect(result).to be false
        expect(sent).to eq(['untie my mallet from my toolbelt', 'untie my mallet from my toolbelt', 'get my mallet'])
      end

      # The belt untie and the plain untie each get one safe-room visit, so
      # this call makes two; neither untie is sent more than twice.
      it 'visits safe-room once per untie command when the belt falls through to a tied GET' do
        reply_with(wounded, untie_what, tied, wounded)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, belt, true)).to be false
        expect(drc).to have_received(:wait_for_script_to_complete).with('safe-room', ['force']).twice
        expect(sent).to eq(['untie my mallet from my toolbelt'] * 2 + ['get my mallet'] + ['untie my mallet'] * 2)
        expect(Lich::Messaging).to have_received(:msg).with('bold', 'DRCC: Your wounds still hinder untying: mallet')
      end
    end

    context 'when the GET says the item is tied' do
      it 'returns true after the untie' do
        reply_with(tied, untied)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, nil)).to be true
        expect(sent).to eq(['get my mallet', 'untie my mallet'])
      end

      it 'visits safe-room once when wounds hinder, then unties again' do
        reply_with(tied, wounded, untied)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, nil)).to be true
        expect(drc).to have_received(:wait_for_script_to_complete).once
        expect(sent).to eq(['get my mallet', 'untie my mallet', 'untie my mallet'])
      end

      it 'returns false after one safe-room trip when wounds persist and skip_exit is true' do
        reply_with(tied, wounded)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, nil, true)).to be false
        expect(drc).to have_received(:wait_for_script_to_complete).once
        expect(sent).to eq(['get my mallet', 'untie my mallet', 'untie my mallet'])
      end

      it 'stops the script when wounds persist and skip_exit is false' do
        reply_with(tied, wounded)

        expect { DRCC.get_crafting_item('mallet', 'backpack', nil, nil) }.to raise_error(SystemExit)
      end

      it 'returns true without stopping when wounds persist but the item is in hand' do
        reply_with(tied, wounded)
        allow(drci).to receive(:in_hands?).with('mallet').and_return(true)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, nil)).to be true
        expect(drc).to have_received(:wait_for_script_to_complete).once
        expect(sent).to eq(['get my mallet', 'untie my mallet', 'untie my mallet'])
        expect(drc).not_to have_received(:beep)
      end

      it 'returns true when the untie finds nothing but the item is in hand' do
        reply_with(tied, untie_what)
        allow(drci).to receive(:in_hands?).with('mallet').and_return(true)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, nil)).to be true
        expect(sent).to eq(['get my mallet', 'untie my mallet'])
        expect(drc).not_to have_received(:beep)
      end

      it 'stops the script when the untie finds nothing and the item is not in hand' do
        reply_with(tied, untie_what)

        expect { DRCC.get_crafting_item('mallet', 'backpack', nil, nil) }.to raise_error(SystemExit)
        expect(sent).to eq(['get my mallet', 'untie my mallet'])
        expect(drc).to have_received(:beep)
        expect(Lich::Messaging).to have_received(:msg).with('bold', /Cannot continue crafting/)
      end

      it 'returns false when the untie finds nothing, the item is not in hand, and skip_exit is true' do
        reply_with(tied, untie_what)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, nil, true)).to be false
        expect(sent).to eq(['get my mallet', 'untie my mallet'])
        expect(drc).to have_received(:beep)
        expect(Lich::Messaging).not_to have_received(:msg).with('bold', /Cannot continue crafting/)
      end

      # A timed-out untie counts only when the untie brought a new mallet
      # into hand (a GameObj hand id not held before the GET).
      it 'is true when the untie times out but a new mallet came into hand, without stopping' do
        allow(drci).to receive(:in_hands?).and_call_original
        reply_with(tied, '')
        allow(drc).to receive(:bput).with('untie my mallet', any_args) do |command|
          sent << command
          hands(right: mallet)
          ''
        end

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, nil)).to be true
        expect(sent).to eq(['get my mallet', 'untie my mallet'])
        expect(drc).not_to have_received(:beep)
      end

      it 'is false when the untie times out with nothing new in hand, without stopping' do
        reply_with(tied, '')

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, nil)).to be false
        expect(sent).to eq(['get my mallet', 'untie my mallet'])
        expect(drc).not_to have_received(:beep)
      end

      it 'is false when the untie times out and the only mallet in hand was held before the GET' do
        hands(right: mallet)
        reply_with(tied, '')
        allow(drci).to receive(:in_hands?).and_call_original
        expect(drci.in_hands?('mallet')).to be(true)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, nil)).to be false
        expect(drc).not_to have_received(:beep)
      end
    end

    # Each untie arm detects wounds with the pattern its caller waits for, so
    # editing one wounds constant cannot silently skip the safe-room trip.
    context 'when a wounds pattern differs from the other' do
      it 'visits safe-room on the belt path when BELT_UNTIE_WOUNDED alone matches' do
        stub_const('Lich::DragonRealms::DRCC::BELT_UNTIE_WOUNDED', /^Belt wounds hinder/)
        reply_with('Belt wounds hinder', untied)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, belt, true)).to be true
        expect(drc).to have_received(:wait_for_script_to_complete).with('safe-room', ['force']).once
      end

      it 'visits safe-room on the "You should untie" path when UNTIE_WOUNDED alone matches' do
        stub_const('Lich::DragonRealms::DRCC::UNTIE_WOUNDED', /^Plain wounds hinder/)
        reply_with(tied, 'Plain wounds hinder', untied)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, nil, true)).to be true
        expect(drc).to have_received(:wait_for_script_to_complete).with('safe-room', ['force']).once
      end
    end

    # DRCI.held_id reads the GameObj hands; where an example sets them,
    # DRCI.in_hands? reads them too (the real one, not the before block's
    # stub).
    context 'when the GET reply matches nothing (bput timed out)' do
      it 'is false with nothing new in hand, and does not stop the script' do
        reply_with('')

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, nil)).to be false
        expect(drc).not_to have_received(:beep)
      end

      it 'is true when a new mallet came into hand while the GET waited' do
        allow(drci).to receive(:in_hands?).and_call_original
        allow(drc).to receive(:bput) do |command|
          sent << command
          hands(left: mallet)
          ''
        end

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, nil)).to be true
        expect(drc).not_to have_received(:beep)
      end

      it 'is false when the only mallet in hand was already held before the GET' do
        hands(left: mallet)
        reply_with('')
        allow(drci).to receive(:in_hands?).and_call_original
        expect(drci.in_hands?('mallet')).to be(true)

        expect(DRCC.get_crafting_item('mallet', 'backpack', nil, nil)).to be false
        expect(drc).not_to have_received(:beep)
      end
    end

    # The untie and failure helpers are internal; scripts can only reach them
    # through get_crafting_item.
    context 'its helpers' do
      it 'are not public DRCC methods' do
        expect(DRCC).not_to respond_to(:untie_crafting_item)
        expect(DRCC).not_to respond_to(:crafting_item_failed)
        expect { DRCC.crafting_item_failed('x', true) }.to raise_error(NoMethodError, /private method/)
      end
    end

    # Every ordered sequence of four replies (the last one repeats), from the
    # belt and without it, with the item in hand afterwards and without: the
    # method always ends with a boolean or, without skip_exit, an exit. It
    # sends each command at most twice (the GET once), and visits safe-room at
    # most once per untie command. With the item in hand all along (held
    # before the GET, so DRCI.in_hands? says so but no new GameObj hand id
    # appears), only a GET answered "can't quite lift it" or "You need a free
    # hand", or a call whose last reply timed out (a timed-out GET or untie
    # counts only a newly held item), ends in anything but true.
    context 'across every sequence of four replies' do
      let(:replies) { [got, pickup, already, heavy, no_free_hand, not_found, tied, untied, untie_what, wounded, ''] }

      # Stubbed once, reading the loop's state, as re-stubbing in every one of
      # the 117,128 iterations would dominate the run time.
      # :slow: an exhaustive 117,128-iteration sweep of every four-reply sequence; complete coverage for about 4 s.
      it 'is bounded and honours skip_exit', :slow do
        queue = []
        exchanges = []
        held = false
        trips = 0
        allow(drc).to receive(:bput) do |command, *patterns|
          sent << command
          reply = queue.size > 1 ? queue.shift : queue.first
          matched = bput_result(reply, patterns)
          exchanges << [command, reply, matched]
          matched
        end
        allow(drci).to receive(:in_hands?) { held }
        allow(drc).to receive(:wait_for_script_to_complete) { trips += 1 }

        replies.product(replies, replies, replies).each do |sequence|
          [nil, belt].each do |which_belt|
            [true, false].each do |skip_exit|
              [true, false].each do |held_after|
                sent.clear
                exchanges.clear
                queue = sequence.dup
                held = held_after
                trips = 0
                label = "#{sequence.inspect} belt=#{!which_belt.nil?} skip_exit=#{skip_exit} held=#{held_after}"

                result = :exited
                begin
                  result = DRCC.get_crafting_item('mallet', 'backpack', nil, which_belt, skip_exit)
                  expect(result).to(satisfy(label) { |value| [true, false].include?(value) })
                rescue SystemExit
                  expect(skip_exit).to be(false), "exited despite skip_exit: #{label}"
                end
                expect(trips).to be <= sent.uniq.count { |command| command.start_with?('untie') }, label
                expect(sent.tally.values.max).to be <= 2, label
                expect(sent.count { |command| command.start_with?('get') }).to be <= 1, label
                next unless held_after

                lifted = exchanges.none? { |command, reply, _matched| command.start_with?('get') && [heavy, no_free_hand].include?(reply) }
                # bput returned '' (no pattern matched) to the last command.
                timed_out = exchanges.last.last.empty?
                expect(result == true).to eq(lifted && !timed_out), label
              end
            end
          end
        end
      end
    end
  end

  describe '.stow_crafting_item' do
    let(:belt) { { 'name' => "forger's belt", 'items' => ['tongs'] } }
    let(:tie) { "tie my tongs to my forger's belt" }
    let(:bag_put) { 'put my tongs in my backpack' }
    let(:wounds) { 'Your wounds hinder your ability to do that.' }
    let(:attach) { "You attach the tongs to your forger's belt." }
    let(:sent) { [] }
    let(:tie_replies) { [] }
    let(:bag_put_reply) { 'You put your tongs in your backpack.' }
    # STOW (DRCI.stow_item?) after a bag refusal; the stow pack takes it.
    let(:stow_reply) { 'You put your tongs in your rucksack.' }
    # DRC.right_hand / DRC.left_hand: the shortened hand names, nil when empty.
    # A failed PUT or STOW leaves them as they are.
    let(:right_hand) { 'tongs' }
    let(:left_hand) { nil }
    # The safe-room stub moves the character, so only a room id read before
    # the trip walks back to the crafting room (8775).
    let(:room_id) { [8775] }

    before(:each) do
      # Same contract as the real DRC.bput: String patterns become /pattern/i and
      # the matched text (not the whole line) is returned; '' on a timeout.
      # A non-empty reply that no pattern matches raises: the real bput would
      # wait out its 15 s timeout and print a debug block instead.
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        # main retried without limit; stop the example instead of the stack.
        raise 'tie sent a third time' if sent.count { |c| c.start_with?('tie ') } > 2

        line = if command.start_with?('tie ')
                 tie_replies.shift.to_s
               elsif command.start_with?('stow ')
                 stow_reply
               else
                 bag_put_reply
               end
        match = patterns.flatten.lazy.map { |p| line.match(p.is_a?(Regexp) ? p : /#{p}/i) }.find(&:itself)
        raise "real bput would wait 15 s: #{line.inspect} matches none of #{patterns.flatten.inspect}" if match.nil? && !line.empty?

        match ? match.to_a.first : ''
      end
      allow(DRC).to receive(:wait_for_script_to_complete) do |script, args|
        sent << "#{script} #{args.join(' ')}"
        room_id[0] = 1
      end
      allow(DRC).to receive(:right_hand) { right_hand }
      allow(DRC).to receive(:left_hand) { left_hand }
      # The real DRCI.in_hands?, watched: a PUT or STOW that succeeded must
      # not read the hands, which the game may not have updated yet.
      allow(DRCI).to receive(:in_hands?).and_call_original
      allow(DRCT).to receive(:walk_to) { |room| sent << "walk #{room}" }
      allow(Room).to receive(:current) { OpenStruct.new(id: room_id.first) }
      allow(DRCC).to receive(:fput) { |command| sent << command }
      allow(Lich::Messaging).to receive(:msg)
    end

    it 'keeps the belt tie helper out of the public DRCC API' do
      expect(DRCC).not_to respond_to(:tie_to_crafting_belt?)
      expect { DRCC.tie_to_crafting_belt?('tongs', belt) }.to raise_error(NoMethodError, /private method/)
    end

    it 'returns nil without sending anything when there is no tool name' do
      expect(DRCC.stow_crafting_item(nil, 'backpack', belt)).to be_nil
      expect(sent).to be_empty
    end

    it 'ties a belt tool and returns true' do
      tie_replies << attach
      expect(DRCC.stow_crafting_item('tongs', 'backpack', belt)).to be(true)
      expect(sent).to eq([tie])
      expect(Lich::Messaging).not_to have_received(:msg)
    end

    it 'counts a tool that is already tied off as tied' do
      tie_replies << 'The tongs has already been tied off.'
      expect(DRCC.stow_crafting_item('tongs', 'backpack', belt)).to be(true)
      expect(sent).to eq([tie])
    end

    it 'puts a tool that is not on the belt list in the bag without a tie' do
      expect(DRCC.stow_crafting_item('hammer', 'backpack', belt)).to be(true)
      expect(sent).to eq(['put my hammer in my backpack'])
    end

    it 'puts the tool in the bag when there is no belt' do
      expect(DRCC.stow_crafting_item('tongs', 'backpack', nil)).to be(true)
      expect(sent).to eq([bag_put])
      expect(DRCI).not_to have_received(:in_hands?)
    end

    [
      'You put your tongs in your backpack.',
      'You tuck your tongs into your backpack.',
      'You combine the stacks.'
    ].each do |reply|
      context "when the PUT reply is the success line #{reply.inspect}" do
        let(:bag_put_reply) { reply }

        # The hand tag may still show the tongs when the line arrives.
        it 'returns true without reading the hands' do
          expect(DRCC.stow_crafting_item('tongs', 'backpack', nil)).to be(true)
          expect(sent).to eq([bag_put])
          expect(DRCI).not_to have_received(:in_hands?)
        end
      end
    end

    [
      "There's no more free ties on the belt.",
      'Tie what?',
      'You must be holding the tongs to do that.',
      'You are a little too busy to do that.',
      'The tongs doesn\'t seem to fit.',
      'You should close the fan first.',
      "Tie it off when it's empty?",
      ''
    ].each do |reply|
      it "puts the tool in the bag without a safe-room trip after #{reply.empty? ? 'no reply' : reply.inspect}" do
        tie_replies << reply
        expect(DRCC.stow_crafting_item('tongs', 'backpack', belt)).to be(true)
        expect(sent).to eq([tie, bag_put])
        expect(Lich::Messaging).to have_received(:msg)
          .with('bold', "DRCC: Failed to tie tongs to forger's belt. Stowing it off the belt instead.").once
      end
    end

    it 'goes to safe-room once for wounds, then ties again' do
      tie_replies.push(wounds, attach)
      expect(DRCC.stow_crafting_item('tongs', 'backpack', belt)).to be(true)
      expect(sent).to eq([tie, 'safe-room force', 'walk 8775', tie])
      expect(Lich::Messaging).to have_received(:msg)
        .with('bold', "DRCC: Wounds hinder tying tongs to forger's belt. Visiting safe-room, then trying once more.").once
      expect(Lich::Messaging).not_to have_received(:msg).with('bold', /Failed to tie/)
    end

    it 'puts the tool in the bag when wounds still hinder the tie after safe-room' do
      tie_replies.push(wounds, wounds)
      expect(DRCC.stow_crafting_item('tongs', 'backpack', belt)).to be(true)
      expect(sent).to eq([tie, 'safe-room force', 'walk 8775', tie, bag_put])
      expect(Lich::Messaging).to have_received(:msg).with('bold', /Wounds hinder tying tongs/).once
      expect(Lich::Messaging).to have_received(:msg).with('bold', /Failed to tie tongs/).once
    end

    it 'puts the tool in the bag when the tie after safe-room fails another way' do
      tie_replies.push(wounds, 'Tie what?')
      expect(DRCC.stow_crafting_item('tongs', 'backpack', belt)).to be(true)
      expect(sent).to eq([tie, 'safe-room force', 'walk 8775', tie, bag_put])
    end

    context 'when the bag has no room' do
      let(:bag_put_reply) { "There's no room in the backpack." }

      it 'stows the tool after a failed tie and returns true' do
        tie_replies << 'Tie what?'
        expect(DRCC.stow_crafting_item('tongs', 'backpack', belt)).to be(true)
        expect(sent).to eq([tie, bag_put, 'stow my tongs'])
      end
    end

    context 'when the tool will not fit in the bag' do
      # Enchanting, November 2026: a brazier that would not go in a satchel.
      let(:bag_put) { 'put my brazier in my leather satchel' }
      let(:bag_put_reply) { "You just can't get the small brazier to fit in the leather satchel, no matter how you arrange it." }

      it 'stows the tool instead of waiting out the PUT, and returns true' do
        expect(DRCC.stow_crafting_item('brazier', 'leather satchel', nil)).to be(true)
        expect(sent).to eq([bag_put, 'stow my brazier'])
      end
    end

    # The other refusals DRCI::PUT_AWAY_ITEM_FAILURE_PATTERNS knows that leave
    # the tool in hand; each used to wait out bput and return with it held.
    # Only the phrase is on record for "even after stuffing" and "completely
    # full", so those two lines are built around it.
    [
      "There isn't any more room in the backpack for that.",
      "That's too heavy to go in there!",
      'The tongs is too heavy to go in there!',
      'The tongs is too long to fit in the backpack.',
      'The backpack is too small to hold that.',
      "You can't fit the tongs in the backpack, even after stuffing it.",
      'The backpack is completely full.',
      "You can't do that."
    ].each do |reply|
      context "when the PUT reply is #{reply.inspect}" do
        let(:bag_put_reply) { reply }

        it 'stows the tool instead of waiting out the PUT, and returns true' do
          expect(DRCC.stow_crafting_item('tongs', 'backpack', nil)).to be(true)
          expect(sent).to eq([bag_put, 'stow my tongs'])
        end
      end
    end

    [
      'Bob says, "My backpack is completely full, even after stuffing it."',
      'Bob says, "The brazier is too small to hold that."'
    ].each do |speech|
      context "when another player says #{speech.inspect}" do
        let(:bag_put_reply) { speech }

        it "doesn't take the speech for a refusal" do
          expect { DRCC.stow_crafting_item('tongs', 'backpack', nil) }.to raise_error(/real bput would wait 15 s/)
        end
      end
    end

    # taskmaster, 2026-11: "put my leather in my bucket" found the worn
    # "sinuous leathers" first, so the game answered "Perhaps you should be
    # holding that first." and the rat-pelt leather stayed in hand. That
    # reply matched nothing, bput waited 15 s, and stow_crafting_item said
    # true; the next ORDER then failed on the full hands.
    context 'when the PUT matches an item that is not held and the tool stays in hand' do
      let(:bag_put) { 'put my leather in my bucket' }
      let(:bag_put_reply) { 'Perhaps you should be holding that first.' }
      let(:right_hand) { 'rat-pelt leather' }

      it 'returns false at once and says the tool is still held' do
        expect(DRCC.stow_crafting_item('leather', 'bucket', nil)).to be(false)
        expect(sent).to eq([bag_put])
        expect(Lich::Messaging).to have_received(:msg)
          .with('bold', 'DRCC: Could not put leather in bucket. It is still in your hands.').once
      end

      context 'with the leather in the left hand' do
        let(:right_hand) { 'steel tongs' }
        let(:left_hand) { 'rat-pelt leather' }

        it 'returns false' do
          expect(DRCC.stow_crafting_item('leather', 'bucket', nil)).to be(false)
        end
      end
    end

    # The hands as the game feed leaves them: GameObj hand objects, an empty
    # one with id nil and name 'Empty', read through the real DRC.right_hand /
    # DRC.left_hand (which turn 'Empty' into nil) and the real DRCI.in_hands?.
    context 'with the real DRC hand readers over GameObj hands' do
      let(:game_right) { MockGameObj.new(id: nil, name: 'Empty') }
      let(:game_left) { MockGameObj.new(id: nil, name: 'Empty') }

      before(:each) do
        allow(DRC).to receive(:right_hand).and_call_original
        allow(DRC).to receive(:left_hand).and_call_original
        allow(Lich::Common::GameObj).to receive(:right_hand) { game_right }
        allow(Lich::Common::GameObj).to receive(:left_hand) { game_left }
      end

      ['What were you referring to?', 'Perhaps you should be holding that first.', ''].each do |reply|
        label = reply.empty? ? 'no reply' : reply.inspect
        context "when the PUT gets #{label} with both hands Empty" do
          let(:bag_put_reply) { reply }

          it 'returns true and stays quiet: nothing is left to put away' do
            expect(DRCC.stow_crafting_item('tongs', 'backpack', nil)).to be(true)
            expect(sent).to eq([bag_put])
            expect(DRC).to have_received(:right_hand).at_least(:once)
            expect(Lich::Messaging).not_to have_received(:msg)
          end
        end
      end

      context 'when the PUT gets "Perhaps you should be holding that first." with the leather held' do
        let(:bag_put) { 'put my leather in my bucket' }
        let(:bag_put_reply) { 'Perhaps you should be holding that first.' }
        let(:game_left) { MockGameObj.new(id: '412345', noun: 'leather', name: 'rat-pelt leather') }

        it 'returns false and says the tool is still held' do
          expect(DRCC.stow_crafting_item('leather', 'bucket', nil)).to be(false)
          expect(Lich::Messaging).to have_received(:msg)
            .with('bold', 'DRCC: Could not put leather in bucket. It is still in your hands.').once
        end
      end

      # Pins DRCI.in_hands?'s word-prefix match (/\bleather/i) for a name
      # that held_id does not resolve: no held item has the noun "leather",
      # so the PUT and the still-held check go by name, and a held "leather
      # backpack" counts as the leather. When held_id does resolve, the check
      # goes by id instead (common_crafting_by_held_id_spec.rb).
      context 'when the PUT gets "What were you referring to?" and a different held item starts with the noun' do
        let(:bag_put) { 'put my leather in my bucket' }
        let(:bag_put_reply) { 'What were you referring to?' }
        let(:game_left) { MockGameObj.new(id: '3', noun: 'backpack', name: 'leather backpack') }

        it 'returns false: the prefix match takes the backpack for the leather' do
          expect(DRCC.stow_crafting_item('leather', 'bucket', nil)).to be(false)
          expect(Lich::Messaging).to have_received(:msg)
            .with('bold', 'DRCC: Could not put leather in bucket. It is still in your hands.').once
        end
      end
    end

    # A not-found or not-held reply, or a timeout: false only while the tool
    # is still in a hand. With nothing matching held there is nothing left to
    # put away, so it stays true; spin.lic:38 reads false as "the bag refused
    # the scissors" and moves on to the other bag.
    [
      'Perhaps you should be holding that first.',
      'What were you referring to?',
      'I could not find what you were referring to.',
      ''
    ].each do |reply|
      label = reply.empty? ? 'no reply' : reply.inspect
      context "when the PUT gets #{label}" do
        let(:bag_put_reply) { reply }

        it 'returns false without a STOW while the tool is still in a hand' do
          expect(DRCC.stow_crafting_item('tongs', 'backpack', nil)).to be(false)
          expect(sent).to eq([bag_put])
          expect(Lich::Messaging).to have_received(:msg)
            .with('bold', 'DRCC: Could not put tongs in backpack. It is still in your hands.').once
        end

        it 'returns false after a failed belt tie as well' do
          tie_replies << 'You must be holding the tongs to do that.'
          expect(DRCC.stow_crafting_item('tongs', 'backpack', belt)).to be(false)
          expect(sent).to eq([tie, bag_put])
        end

        context 'with both hands empty' do
          let(:right_hand) { nil }

          it 'returns true and stays quiet: nothing is left to put away' do
            expect(DRCC.stow_crafting_item('tongs', 'backpack', nil)).to be(true)
            expect(sent).to eq([bag_put])
            expect(DRCI).to have_received(:in_hands?).with('tongs')
            expect(Lich::Messaging).not_to have_received(:msg)
          end
        end

        context 'with another item in hand' do
          let(:right_hand) { 'steel hammer' }

          it 'returns true' do
            expect(DRCC.stow_crafting_item('tongs', 'backpack', nil)).to be(true)
          end
        end
      end
    end

    # Speech that arrives before the real PUT reply, with the tool still in
    # hand because the game has not answered yet: taking it for the reply
    # would return false for a PUT that then succeeds (spin.lic:38 would
    # switch bags, forge.lic:1621 would log "Failed to stow").
    [
      'Bob says, "Perhaps you should be holding that first."',
      'Bob says, "What were you referring to?"',
      'Bob says, "I could not find what you were referring to."'
    ].each do |speech|
      context "when another player says #{speech.inspect} with the tool held" do
        let(:bag_put_reply) { speech }

        it "doesn't take the speech for the PUT reply" do
          expect { DRCC.stow_crafting_item('tongs', 'backpack', nil) }.to raise_error(/real bput would wait 15 s/)
          expect(Lich::Messaging).not_to have_received(:msg)
        end
      end
    end

    # The STOW fallback used to be an unchecked fput, so a full stow pack
    # still returned true with the tool in hand.
    context 'when the bag is full and the STOW is refused too' do
      let(:bag_put_reply) { "There isn't any more room in the backpack for that." }
      let(:stow_reply) { "There isn't any more room in the rucksack for that." }

      it 'returns false and says so' do
        expect(DRCC.stow_crafting_item('tongs', 'backpack', nil)).to be(false)
        expect(sent).to eq([bag_put, 'stow my tongs'])
        expect(Lich::Messaging).to have_received(:msg)
          .with('bold', 'DRCC: backpack would not take tongs, and stowing it failed too. It is still in your hands.').once
      end
    end

    context 'when the bag is full and the STOW gets no reply' do
      let(:bag_put_reply) { "There's no room in the backpack." }
      let(:stow_reply) { '' }

      it 'returns false while the tool is held' do
        expect(DRCC.stow_crafting_item('tongs', 'backpack', nil)).to be(false)
        expect(sent).to eq([bag_put, 'stow my tongs'])
      end

      context 'with both hands empty' do
        let(:right_hand) { nil }

        it 'returns true' do
          expect(DRCC.stow_crafting_item('tongs', 'backpack', nil)).to be(true)
        end
      end
    end

    context 'when the bag is full and the STOW needs a free hand' do
      let(:bag_put_reply) { "There isn't any more room in the backpack for that." }
      let(:stow_reply) { 'You need a free hand to do that.' }

      it 'returns false' do
        expect(DRCC.stow_crafting_item('tongs', 'backpack', nil)).to be(false)
        expect(sent).to eq([bag_put, 'stow my tongs'])
      end
    end

    context 'when the bag refuses the tool' do
      let(:bag_put_reply) { "You can't put that there." }

      it 'returns false, as for any bag tool, after putting it in the other bag' do
        tie_replies << "There's no more free ties on the belt."
        expect(DRCC.stow_crafting_item('tongs', 'backpack', belt)).to be(false)
        expect(sent).to eq([tie, bag_put, 'put my tongs in my other backpack'])
      end
    end

    # Every tie reply DRCI knows (and a timeout), alone and after wounds: the
    # trip and the retry happen only for wounds, at most once, and anything
    # that isn't a tie ends in the bag. A second reply is only read after
    # wounds, so pairs that start with anything else add no behaviour.
    # DRCI's /^You don't seem to be able to move/ is left out: the real bput
    # skips that line, so the outcome is the timeout ('') case covered here.
    describe 'for every tie reply, alone and after wounds' do
      success = ["You attach the tongs to your forger's belt.", 'You tie the tongs to the belt.',
                 'The tongs has already been tied off.']
      refusals = ["There's no more free ties on the belt.", 'Tie what?', 'You are a little too busy to do that.',
                  'You must be holding the tongs to do that.', 'You should close the fan first.',
                  'The tongs doesn\'t seem to fit.', "Tie it off when it's empty?", '']
      wound = 'Your wounds hinder your ability to do that.'
      replies = success + refusals + [wound]

      sequences = (success + refusals).map { |reply| [reply] } + replies.map { |reply| [wound, reply] }
      sequences.each do |sequence|
        it "is bounded after #{sequence.map(&:inspect).join(' then ')}" do
          tie_replies.push(*sequence)
          result = DRCC.stow_crafting_item('tongs', 'backpack', belt)

          retried = sequence.first == wound
          tied = success.include?(sequence.last)
          expected = [tie]
          expected += ['safe-room force', 'walk 8775', tie] if retried
          expected << bag_put unless tied
          expect(sent).to eq(expected)
          expect(result).to be(true)
        end
      end
    end
  end

  describe '.check_consumables' do
    let(:get_pins) { 'get my pins from my duffel bag' }
    let(:count_pins) { 'count my pins' }
    let(:put_pins) { 'put my pins in my duffel bag' }
    # Game lines, one queue per command; the stub fails on any extra send.
    # The pins and bag names are those in the dr_saga_containers_speech golden.
    let(:got_pins) { 'You get some straight iron pins from inside your battered black duffel bag.' }
    let(:put_away) { 'You put your pins in your battered black duffel bag.' }
    let(:free_hand) { 'You need a free hand to pick that up.' }
    let(:hands_full) { 'You realize your hands are full, and stop.' }
    let(:replies) { Hash.new { |_hash, command| raise "unexpected command #{command.inspect}" } }
    let(:sent) { [] }
    # What DRCT.order_item returns; the real one runs in the context below.
    let(:order_result) { 'takes some coins from you' }
    let(:dispose_result) { true }

    before(:each) do
      # Same contract as the real DRC.bput: String patterns become /pattern/i,
      # the matched text is returned, '' on a timeout. A non-empty line that no
      # pattern matches raises: the real bput would wait out its 15 s timeout.
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        line = replies[command].shift.to_s
        match = patterns.flatten.lazy.map { |p| line.match(p.is_a?(Regexp) ? p : /#{p}/i) }.find(&:itself)
        raise "real bput would wait 15 s: #{line.inspect} matches none of #{patterns.flatten.inspect}" if match.nil? && !line.empty?

        match ? match.to_a.first : ''
      end
      allow(DRCT).to receive(:order_item) do |room, number|
        sent << "order #{number} at #{room}"
        order_result
      end
      # DRCI.dispose_trash's contract: true when disposed, false when it
      # failed, nil when the item could not be got into a hand.
      allow(DRCT).to receive(:dispose) do |name|
        sent << "dispose #{name}"
        dispose_result
      end
      allow(DRCT).to receive(:walk_to) do |room|
        sent << "walk #{room}"
        true
      end
      allow(Room).to receive(:current) { OpenStruct.new(id: 8775) }
      # The pins are in hand after a GET or an order; nothing else is held.
      allow(DRC).to receive(:right_hand).and_return('iron pins')
      allow(DRC).to receive(:left_hand).and_return(nil)
      allow(Lich::Messaging).to receive(:msg)
    end

    def check(room = 'tool-room', number = 5)
      DRCC.check_consumables('pins', room, number, 'duffel bag', [], nil, 5)
    end

    # sew.lic, hands full (2026-11 incident): the GET got "You need a free
    # hand", bput timed out, and the old else-branch walked to the shop and
    # ordered with full hands ("You realize your hands are full, and stop.").
    it 'returns false without walking or ordering when the GET needs a free hand' do
      replies[get_pins] = [free_hand]
      expect(check).to be(false)
      expect(sent).to eq([get_pins])
      expect(Lich::Messaging).to have_received(:msg)
        .with('bold', 'DRCC: Could not get pins from duffel bag to check it (no free hand). Not buying more.').once
    end

    it 'returns false without walking or ordering when the GET gets no reply' do
      replies[get_pins] = ['']
      expect(check).to be(false)
      expect(sent).to eq([get_pins])
      expect(Lich::Messaging).to have_received(:msg)
        .with('bold', 'DRCC: Could not get pins from duffel bag to check it (no reply). Not buying more.').once
    end

    ['What were you referring to?', 'I could not find what you were referring to.'].each do |reply|
      it "orders, puts the new pins away and walks back after #{reply.inspect}" do
        replies[get_pins] = [reply]
        replies[put_pins] = [put_away]
        expect(check).to be(true)
        expect(sent).to eq([get_pins, 'order 5 at tool-room', put_pins, 'walk 8775'])
      end
    end

    it 'passes an Integer room and a String number through to the order unchanged' do
      replies[get_pins] = ['What were you referring to?']
      replies[put_pins] = [put_away]
      expect(check(19_073, '5')).to be(true)
      expect(DRCT).to have_received(:order_item).with(19_073, '5')
    end

    # DRCT.order_item's failures: nil (no coins, full hands, a shop it could
    # not reach) and '' (a timeout, which is truthy). Neither leaves pins to
    # put away, so no PUT; the walk back still happens.
    [nil, ''].each do |failed|
      context "when the order returns #{failed.inspect}" do
        let(:order_result) { failed }

        it 'returns false and walks back without a PUT' do
          replies[get_pins] = ['What were you referring to?']
          expect(check).to be(false)
          expect(sent).to eq([get_pins, 'order 5 at tool-room', 'walk 8775'])
          expect(Lich::Messaging).to have_received(:msg)
            .with('bold', 'DRCC: Could not buy pins (order 5 at tool-room). Not putting anything away.').once
        end
      end
    end

    it 'keeps pins with enough uses: counts, puts them back and buys nothing' do
      replies[get_pins] = [got_pins]
      # Built around the COUNT_USES_MESSAGES phrase.
      replies[count_pins] = ['The straight iron pins has 12 uses remaining.']
      replies[put_pins] = [put_away]
      expect(check).to be(true)
      expect(sent).to eq([get_pins, count_pins, put_pins, 'walk 8775'])
    end

    # GET while invisible: DRCI::GET_ITEM_SUCCESS_PATTERNS lists the
    # /^You fade in for a moment as you/ prefix. The rest of this line is
    # code-derived (no game log of it in this repo).
    it 'counts and keeps pins got while invisible ("You fade in for a moment as you ...")' do
      replies[get_pins] = ['You fade in for a moment as you get some straight iron pins from inside your battered black duffel bag.']
      replies[count_pins] = ['The straight iron pins has 12 uses remaining.']
      replies[put_pins] = [put_away]
      expect(check).to be(true)
      expect(sent).to eq([get_pins, count_pins, put_pins, 'walk 8775'])
    end

    it 'returns false after walking back when the PUT of kept pins leaves them in hand' do
      replies[get_pins] = [got_pins]
      replies[count_pins] = ['The straight iron pins has 12 uses remaining.']
      replies[put_pins] = ['Perhaps you should be holding that first.']
      expect(check).to be(false)
      expect(sent).to eq([get_pins, count_pins, put_pins, 'walk 8775'])
      expect(Lich::Messaging).to have_received(:msg)
        .with('bold', 'DRCC: Could not put pins in duffel bag. It is still in your hands.').once
    end

    it 'returns false after walking back when the bought pins cannot be put away' do
      replies[get_pins] = ['What were you referring to?']
      replies[put_pins] = ["There isn't any more room in the duffel bag for that."]
      replies['stow my pins'] = ['You need a free hand to do that.']
      expect(check).to be(false)
      expect(sent).to eq([get_pins, 'order 5 at tool-room', put_pins, 'stow my pins', 'walk 8775'])
      expect(Lich::Messaging).to have_received(:msg)
        .with('bold', 'DRCC: duffel bag would not take pins, and stowing it failed too. It is still in your hands.').once
    end

    it 'returns true when the bought pins go to the stow container after a full bag' do
      replies[get_pins] = ['What were you referring to?']
      replies[put_pins] = ["There isn't any more room in the duffel bag for that."]
      replies['stow my pins'] = ['You put your pins in your rucksack.']
      expect(check).to be(true)
      expect(sent).to eq([get_pins, 'order 5 at tool-room', put_pins, 'stow my pins', 'walk 8775'])
    end

    # stow_crafting_item answers false here too: the pins are not in the
    # duffel bag that the next check_consumables will GET from.
    it 'returns false when the duffel bag refuses the pins and they go to the other one' do
      replies[get_pins] = [got_pins]
      replies[count_pins] = ['The straight iron pins has 12 uses remaining.']
      replies[put_pins] = ["You can't put that there."]
      allow(DRCC).to receive(:fput) { |command| sent << command }
      expect(check).to be(false)
      expect(sent).to eq([get_pins, count_pins, put_pins, 'put my pins in my other duffel bag', 'walk 8775'])
    end

    it 'replaces worn pins with one put and one walk back, not two' do
      replies[get_pins] = [got_pins, 'What were you referring to?']
      replies[count_pins] = ['The straight iron pins has 2 uses remaining.']
      replies[put_pins] = [put_away]
      expect(check).to be(true)
      expect(sent).to eq([get_pins, count_pins, 'dispose pins', get_pins, 'order 5 at tool-room', put_pins, 'walk 8775'])
    end

    # The pins path loops the same way: the replacing GET by name finds the
    # worn pins still in hand.
    context 'when the dispose of worn pins fails and they are still in hand' do
      let(:dispose_result) { false }

      it 'returns false after one dispose, without a second GET or an order' do
        replies[get_pins] = [got_pins]
        replies[count_pins] = ['The straight iron pins has 2 uses remaining.']
        expect(check).to be(false)
        expect(sent).to eq([get_pins, count_pins, 'dispose pins'])
      end
    end

    it 'returns false when the GET after disposing worn pins needs a free hand' do
      replies[get_pins] = [got_pins, free_hand]
      replies[count_pins] = ['The straight iron pins has 2 uses remaining.']
      expect(check).to be(false)
      expect(sent).to eq([get_pins, count_pins, 'dispose pins', get_pins])
    end

    context 'when the replacement order fails' do
      let(:order_result) { nil }

      it 'returns false with one walk back and no PUT' do
        replies[get_pins] = [got_pins, 'What were you referring to?']
        replies[count_pins] = ['The straight iron pins has 2 uses remaining.']
        expect(check).to be(false)
        expect(sent).to eq([get_pins, count_pins, 'dispose pins', get_pins, 'order 5 at tool-room', 'walk 8775'])
      end
    end

    [
      'Bob says, "What were you referring to?"',
      'Bob says, "You need a free hand to pick that up."',
      'Bob says, "You get nothing."'
    ].each do |speech|
      it "doesn't take #{speech.inspect} for the GET reply" do
        replies[get_pins] = [speech]
        expect { check }.to raise_error(/real bput would wait 15 s/)
        expect(sent).to eq([get_pins])
      end
    end

    # A consumable the crafting belt lists lives on the belt. Before the
    # fix, the GET went to the bag only: forge.lic with 'wire.brush' on its
    # forging_belt found no brush in the bag, bought one and
    # stow_crafting_item tied it on, so every run added a brush to the
    # toolstrap (user report, 2026-12). Reply lines are code-derived from
    # the BELT_UNTIE_*, TIE_ITEM_SUCCESS_PATTERNS and COUNT_USES patterns,
    # in the game's form for the pins lines above.
    context 'when the crafting belt lists the consumable' do
      let(:belt) { { 'name' => 'agonite.toolstrap', 'items' => ['muracite.tongs', 'stirring.rod', 'wire.brush'] } }
      let(:untie_brush) { 'untie my wire brush from my agonite.toolstrap' }
      let(:get_brush) { 'get my wire brush from my forging kit' }
      let(:count_brush) { 'count my wire brush' }
      let(:tie_brush) { 'tie my wire brush to my agonite.toolstrap' }
      let(:untied) { 'You untie a stiff wire brush from your agonite toolstrap.' }
      let(:untie_what) { 'Untie what?' }
      let(:wounded) { 'Your wounds hinder your ability to do that.' }
      let(:tied) { 'You tie your wire brush to your agonite toolstrap.' }
      let(:plenty) { 'The stiff wire brush has 12 uses remaining.' }
      let(:worn) { 'The stiff wire brush has 2 uses remaining.' }

      before(:each) do
        allow(DRC).to receive(:right_hand).and_return('stiff wire brush')
        allow(DRC).to receive(:wait_for_script_to_complete) { |script, _args| sent << "run #{script}" }
      end

      def check_brush
        DRCC.check_consumables('wire brush', 'finisher-room', 10, 'forging kit', [], belt, 5)
      end

      it 'unties, counts and ties back a brush with enough uses, without a GET or an order' do
        replies[untie_brush] = [untied]
        replies[count_brush] = [plenty]
        replies[tie_brush] = [tied]
        expect(check_brush).to be(true)
        expect(sent).to eq([untie_brush, count_brush, tie_brush, 'walk 8775'])
      end

      it 'counts a brush the game says is already held ("You are already ...")' do
        replies[untie_brush] = ['You are already holding that.']
        replies[count_brush] = [plenty]
        replies[tie_brush] = [tied]
        expect(check_brush).to be(true)
        expect(sent).to eq([untie_brush, count_brush, tie_brush, 'walk 8775'])
      end

      it 'disposes of a worn brush, then buys one and ties it on when neither the belt nor the bag has another' do
        replies[untie_brush] = [untied, untie_what]
        replies[count_brush] = [worn]
        replies[get_brush] = ['What were you referring to?']
        replies[tie_brush] = [tied]
        expect(check_brush).to be(true)
        expect(sent).to eq([untie_brush, count_brush, 'dispose wire brush', untie_brush, get_brush,
                            'order 10 at finisher-room', tie_brush, 'walk 8775'])
      end

      # The cluttered toolstrap from the report: the extra brushes are used
      # up one by one instead of another being bought.
      it 'disposes of a worn brush and keeps the next one on the belt instead of buying' do
        replies[untie_brush] = [untied, untied]
        replies[count_brush] = [worn, plenty]
        replies[tie_brush] = [tied]
        expect(check_brush).to be(true)
        expect(sent).to eq([untie_brush, count_brush, 'dispose wire brush', untie_brush, count_brush, tie_brush, 'walk 8775'])
        expect(DRCT).not_to have_received(:order_item)
      end

      it 'gets one from the bag when the belt has none, and ties it on' do
        replies[untie_brush] = [untie_what]
        replies[get_brush] = ['You get a stiff wire brush from inside your forging kit.']
        replies[count_brush] = [plenty]
        replies[tie_brush] = [tied]
        expect(check_brush).to be(true)
        expect(sent).to eq([untie_brush, get_brush, count_brush, tie_brush, 'walk 8775'])
      end

      # The belt never said it has none, so it may still hold the brush:
      # buying here would tie on a duplicate, the reported bug.
      it 'looks in the bag but does not buy when the untie gets no reply and no new brush is in hand' do
        replies[untie_brush] = ['']
        replies[get_brush] = ['What were you referring to?']
        expect(check_brush).to be(false)
        expect(sent).to eq([untie_brush, get_brush])
        expect(Lich::Messaging).to have_received(:msg)
          .with('bold', 'DRCC: No reply untying wire brush from agonite.toolstrap, and forging kit has none. Not buying more.').once
      end

      it 'keeps the brush the bag has when the untie gets no reply' do
        replies[untie_brush] = ['']
        replies[get_brush] = ['You get a stiff wire brush from inside your forging kit.']
        replies[count_brush] = [plenty]
        replies[tie_brush] = [tied]
        expect(check_brush).to be(true)
        expect(sent).to eq([untie_brush, get_brush, count_brush, tie_brush, 'walk 8775'])
      end

      it 'does not buy when the untie after disposing of a worn brush gets no reply and the bag has none' do
        replies[untie_brush] = [untied, '']
        replies[count_brush] = [worn]
        replies[get_brush] = ['What were you referring to?']
        expect(check_brush).to be(false)
        expect(sent).to eq([untie_brush, count_brush, 'dispose wire brush', untie_brush, get_brush])
      end

      # Review of #2746: with the worn brush still in hand after a failed
      # dispose, each replacing call unties ("You are already ..."), counts
      # and disposes of the same brush again, without end.
      [false, nil].each do |failed|
        context "when the dispose returns #{failed.inspect} and the worn brush is still in hand" do
          let(:dispose_result) { failed }

          it 'returns false after one dispose instead of untying the same brush again' do
            replies[untie_brush] = Array.new(50) { 'You are already holding that.' }
            replies[count_brush] = Array.new(50) { worn }
            result = Timeout.timeout(5) { check_brush }
            expect(result).to be(false)
            expect(sent).to eq([untie_brush, count_brush, 'dispose wire brush'])
            expect(Lich::Messaging).to have_received(:msg)
              .with('bold', 'DRCC: Could not dispose of worn-out wire brush; it is still in your hands. Not buying more.').once
          end
        end
      end

      context 'when the dispose returns false but the worn brush has left the hands' do
        let(:dispose_result) { false }

        it 'replaces it as for a dispose that worked' do
          hand = 'stiff wire brush'
          allow(DRC).to receive(:right_hand) { hand }
          allow(DRCT).to receive(:dispose) do |name|
            sent << "dispose #{name}"
            hand = nil
            false
          end
          replies[untie_brush] = [untied, untied]
          replies[count_brush] = [worn, plenty]
          replies[tie_brush] = [tied]
          expect(check_brush).to be(true)
          expect(sent).to eq([untie_brush, count_brush, 'dispose wire brush', untie_brush, count_brush, tie_brush, 'walk 8775'])
        end
      end

      it 'counts a brush that arrived in hand after an untie that got no reply' do
        allow(DRCI).to receive(:held_id).and_call_original
        allow(DRCI).to receive(:held_id).with('wire brush', except: []).and_return('4242')
        replies[untie_brush] = ['']
        replies[count_brush] = [plenty]
        replies[tie_brush] = [tied]
        expect(check_brush).to be(true)
        expect(sent).to eq([untie_brush, count_brush, tie_brush, 'walk 8775'])
      end

      it 'returns false without a GET or an order when wounds still hinder the untie and no brush is in hand' do
        allow(DRC).to receive(:right_hand).and_return(nil)
        replies[untie_brush] = [wounded, wounded]
        expect(check_brush).to be(false)
        expect(sent).to eq([untie_brush, 'run safe-room', 'walk 8775', untie_brush])
        expect(Lich::Messaging).to have_received(:msg)
          .with('bold', 'DRCC: Wounds still hinder untying wire brush from agonite.toolstrap. Not buying more.').once
      end

      it 'counts the brush when wounds still hinder the untie but it is in hand' do
        replies[untie_brush] = [wounded, wounded]
        replies[count_brush] = [plenty]
        replies[tie_brush] = [tied]
        expect(check_brush).to be(true)
        expect(sent).to eq([untie_brush, 'run safe-room', 'walk 8775', untie_brush, count_brush, tie_brush, 'walk 8775'])
      end

      it 'does not untie a consumable the belt does not list' do
        belt['items'] = ['muracite.tongs']
        replies[get_brush] = ['You get a stiff wire brush from inside your forging kit.']
        replies[count_brush] = [plenty]
        replies['put my wire brush in my forging kit'] = ['You put your brush in your forging kit.']
        expect(check_brush).to be(true)
        expect(sent).to eq([get_brush, count_brush, 'put my wire brush in my forging kit', 'walk 8775'])
      end
    end

    # The real DRCT.order_item on the stubbed bput: both ORDERs go out and
    # their replies decide what check_consumables does next.
    context 'through the real DRCT.order_item' do
      before(:each) do
        allow(DRCT).to receive(:order_item).and_call_original
      end

      it 'puts the pins away after "takes some coins from you"' do
        replies[get_pins] = ['What were you referring to?']
        replies['order 5'] = ['Just order it again', 'The clerk takes some coins from you and hands you some pins.']
        replies[put_pins] = [put_away]
        expect(check(19_073)).to be(true)
        expect(sent).to eq([get_pins, 'walk 19073', 'order 5', 'order 5', put_pins, 'walk 8775'])
      end

      it 'returns false with no PUT when the confirm ORDER finds the hands full' do
        replies[get_pins] = ['What were you referring to?']
        replies['order 5'] = ['Just order it again', hands_full]
        expect(check(19_073)).to be(false)
        expect(sent).to eq([get_pins, 'walk 19073', 'order 5', 'order 5', 'walk 8775'])
      end

      it 'returns false with no PUT when the confirm ORDER times out' do
        replies[get_pins] = ['What were you referring to?']
        replies['order 5'] = ['Just order it again', '']
        expect(check(19_073)).to be(false)
        expect(sent).to eq([get_pins, 'walk 19073', 'order 5', 'order 5', 'walk 8775'])
      end

      it "returns false after one ORDER on \"You don't have enough coins\"" do
        replies[get_pins] = ['What were you referring to?']
        replies['order 5'] = ["You don't have enough coins"]
        expect(check(19_073)).to be(false)
        expect(sent).to eq([get_pins, 'walk 19073', 'order 5', 'walk 8775'])
      end
    end
  end

  describe '.study_instructions' do
    # Reference the modules the way production resolves them, so the stubs hit
    # the same objects whether or not other specs load the real commons.
    let(:drc) { Lich::DragonRealms::DRC }
    let(:drci) { Lich::DragonRealms::DRCI }
    let(:flags) { Lich::DragonRealms::Flags }
    let(:discard_flag) { DRCC::STUDY_INSTRUCTIONS_DISCARDED_FLAG }

    let(:get_instructions) { 'get my liniment instructions' }
    let(:study_instructions) { 'study my liniment instructions' }
    let(:put_instructions) { "put my liniment instructions in my botanist's toolbag" }

    # Game lines, copied from the timestamped copy of each line in two days
    # of real game logs, 2026-10-25 (".25:N") and 2026-10-26 (".26:N"),
    # unless a comment says the line is code-derived.
    let(:got_instructions) do
      # .25:10795
      ["You get some shining clubmoss liniment instructions from inside your botanist's toolbag."]
    end
    let(:study_again_with_five_uses) do
      # .25:10810, .25:10812
      ['The delicate nature of the instructions will cause them to wear out with use.',
       '[These instructions have only 5 uses remaining.  Study them again to proceed.]']
    end
    let(:study_again_with_one_use) do
      # .25:30338, .25:30340 (the game says "1 uses")
      ['The delicate nature of the instructions will cause them to wear out with use.',
       '[These instructions have only 1 uses remaining.  Study them again to proceed.]']
    end
    let(:study_complete) do
      # .25:10821, .25:10823, .25:10825
      ["You scan the liniment instructions with a glance and confidently discern most of the design's minutiae.",
       'You now feel ready to begin the crafting process.',
       'Roundtime: 7 sec.']
    end
    let(:study_complete_then_tossed) do
      # .25:30345, .25:30347, .25:30349, then .25:30352 after the Roundtime
      ["You scan the liniment instructions with a glance and confidently discern most of the design's minutiae.",
       'You now feel ready to begin the crafting process.',
       'Roundtime: 7 sec.',
       'The instructions have grown so smudged and faded from use that you can no longer make them out, so you toss them away.']
    end
    let(:put_away) { ["You put your instructions in your botanist's toolbag."] } # .25:10833
    let(:what_were_you_referring_to) { ['What were you referring to?'] } # .26:60708 (a GET of missing instructions)
    let(:ambient_only) do
      # .25:30323, an unrelated line; nothing a study waits for
      ["The ka'hurst rivets on your thighband catch your eye as they shimmer with a strikingly green hue, relaxing your mind and helping it focus."]
    end

    let(:sent) { [] }
    let(:watched_flags) { {} }
    let(:lines_after_reply) { [] }

    # Plays +transcripts+ (command => one Array of lines per send; the last
    # one repeats) through a bput with the real one's contract: each line is
    # tried against the patterns in argument order, and the first match's text
    # is returned; '' when no line matches (a timeout). Every line reaches the
    # Flags as DRParser would deliver it. Lines after the matching one arrive
    # later: they reach the Flags at the next waitrt?, as the toss line does
    # in the game (.25:30349 Roundtime, then .25:30352).
    def play(transcripts)
      queues = transcripts.transform_values(&:dup)
      allow(drc).to receive(:bput) do |command, *patterns|
        sent << command
        queue = queues.fetch(command) { raise "unexpected command: #{command.inspect}" }
        reply_to(queue.size > 1 ? queue.shift : queue.first, patterns.flatten)
      end
    end

    def reply_to(lines, patterns)
      regexes = patterns.map { |pattern| pattern.is_a?(Regexp) ? pattern : /#{pattern}/i }
      lines.each_with_index do |line, index|
        deliver_to_flags(line)
        match = regexes.lazy.map { |regex| line.match(regex) }.find(&:itself)
        next unless match

        lines_after_reply.concat(lines.drop(index + 1))
        return match.to_a.first
      end
      ''
    end

    def deliver_to_flags(line)
      watched_flags.each do |key, regexes|
        match = regexes.lazy.map { |regex| line.match(regex) }.find(&:itself)
        flags[key] = match if match
      end
    end

    # An exit that escapes an example ends rspec early with status 0, which
    # would hide every later failure. Turn it into a failure of the example.
    around(:each) do |example|
      example.run
    rescue SystemExit
      raise 'study_instructions stopped the script where the example expected it to continue'
    end

    before(:each) do
      allow(flags).to receive(:add).and_wrap_original do |original, key, *patterns|
        watched_flags[key] = patterns
        original.call(key, *patterns)
      end
      allow(flags).to receive(:delete).and_wrap_original do |original, key|
        watched_flags.delete(key)
        original.call(key)
      end
      allow(DRCC).to receive(:waitrt?) { lines_after_reply.shift(lines_after_reply.size).each { |line| deliver_to_flags(line) } }
      allow(DRCC).to receive(:fput) { |command| sent << command }
      allow(drc).to receive(:beep)
      allow(drci).to receive(:in_hands?).and_return(false)
      allow(Lich::Messaging).to receive(:msg)
    end

    after(:each) { flags.delete(discard_flag) }

    def study(skip_exit: false, bag_items: nil)
      DRCC.study_instructions('liniment instructions', "botanist's toolbag", bag_items, nil, skip_exit)
    end

    it 'keeps its helpers out of the public DRCC API' do
      %i[study_held_instructions study_instructions_outcome study_instructions_failure instructions_uses_left].each do |helper|
        expect(DRCC).not_to respond_to(helper)
      end
    end

    context 'when the game asks for a second study, as it does for every remedy set in the logs' do
      before do
        play(get_instructions   => [got_instructions],
             study_instructions => [study_again_with_five_uses, study_complete],
             put_instructions   => [put_away])
      end

      it 'studies twice by full name, then puts the instructions back' do
        study

        expect(sent).to eq([get_instructions, study_instructions, study_instructions, put_instructions])
      end

      it 'reports the study and one use fewer than the game counted' do
        result = study

        expect(result).to have_attributes(studied?: true, uses_left: 4, discarded?: false)
      end

      it 'prints nothing and does not beep' do
        study

        expect(Lich::Messaging).not_to have_received(:msg)
        expect(drc).not_to have_received(:beep)
      end

      it 'deletes its discard flag' do
        study

        expect(watched_flags).to be_empty
        expect(flags[discard_flag]).to be_nil
      end
    end

    context 'when the study uses the last use and the game tosses the instructions after the Roundtime' do
      before do
        play(get_instructions   => [got_instructions],
             study_instructions => [study_again_with_one_use, study_complete_then_tossed],
             # .25:30361: what the old stow got after the toss.
             put_instructions   => [what_were_you_referring_to])
      end

      it 'does not try to put away instructions it no longer has' do
        study

        expect(sent).to eq([get_instructions, study_instructions, study_instructions])
      end

      it 'reports the study, the toss and no uses left' do
        result = study

        expect(result).to have_attributes(studied?: true, uses_left: 0, discarded?: true)
      end

      it 'deletes its discard flag' do
        study

        expect(watched_flags).to be_empty
        expect(flags[discard_flag]).to be_nil
      end
    end

    context 'when the flag is already set from an earlier toss' do
      it 'starts from a cleared flag and stows the new set' do
        play(get_instructions   => [got_instructions],
             study_instructions => [study_again_with_five_uses, study_complete],
             put_instructions   => [put_away])
        flags[discard_flag] = true

        expect(study).to have_attributes(discarded?: false)
        expect(sent.last).to eq(put_instructions)
      end
    end

    it 'reads a two-digit uses count' do
      play(get_instructions   => [got_instructions],
           # .25:35392, .25:35394
           study_instructions => [['The delicate nature of the instructions will cause them to wear out with use.',
                                   '[These instructions have only 10 uses remaining.  Study them again to proceed.]'],
                                  study_complete],
           put_instructions   => [put_away])

      expect(study.uses_left).to eq(9)
    end

    it 'reads a singular "use" in the count as the last use' do
      # Code-derived, unverified: the logs only show "1 uses" (.25:30340).
      play(get_instructions   => [got_instructions],
           study_instructions => [['[These instructions have only 1 use remaining.  Study them again to proceed.]'], study_complete],
           put_instructions   => [what_were_you_referring_to])

      expect(study).to have_attributes(uses_left: 0, discarded?: true)
      expect(sent).not_to include(put_instructions)
    end

    context 'when the toss line comes after the study has waited out its roundtime' do
      # Code-derived timing: in the logs the toss arrives in the same second as
      # the Roundtime (.25:30349, .25:30352). Here it never reaches the Flag
      # during the call; the "1 uses" prompt (.25:30340) is what is left.
      before do
        play(get_instructions   => [got_instructions],
             study_instructions => [study_again_with_one_use, study_complete],
             # .25:30361: what the old stow got after the toss.
             put_instructions   => [what_were_you_referring_to])
      end

      it 'still does not try to put away the instructions' do
        study

        expect(sent).to eq([get_instructions, study_instructions, study_instructions])
      end

      it 'reports the toss and no uses left' do
        expect(study).to have_attributes(studied?: true, uses_left: 0, discarded?: true)
      end
    end

    context 'when another player quotes the toss line during the study' do
      # The quoted lines are CONSTRUCTED: the toss text is .25:30352; the
      # speech shape is .25:21765 (Etasia says, "...") and the ESP shape is
      # .25:13356 ([General][Xalak] "..."). Neither was seen carrying it.
      let(:toss_text) { 'The instructions have grown so smudged and faded from use that you can no longer make them out, so you toss them away.' }
      let(:speech_quoting_toss) { %(Etasia says, "#{toss_text}") }
      let(:esp_quoting_toss) { %([General][Xalak] "#{toss_text}") }

      it 'still puts away a set with uses left when the speech comes before the Roundtime' do
        play(get_instructions   => [got_instructions],
             study_instructions => [study_again_with_five_uses, [speech_quoting_toss, *study_complete]],
             put_instructions   => [put_away])

        result = study

        expect(sent).to eq([get_instructions, study_instructions, study_instructions, put_instructions])
        expect(result).to have_attributes(studied?: true, uses_left: 4, discarded?: false)
      end

      it 'still puts away a set with uses left when the ESP comes after the Roundtime' do
        play(get_instructions   => [got_instructions],
             study_instructions => [study_again_with_five_uses, [*study_complete, esp_quoting_toss]],
             put_instructions   => [put_away])

        result = study

        expect(sent).to eq([get_instructions, study_instructions, study_instructions, put_instructions])
        expect(result).to have_attributes(studied?: true, uses_left: 4, discarded?: false)
      end
    end

    context 'when another player quotes the study-again prompt during the study' do
      # The quoted lines are CONSTRUCTED: the prompt text is .25:30340; the
      # speech shape is .25:21765 (Etasia says, "..."), the whisper shape is
      # 2026-11-01 game log:29234 (Name whispers, "...") and the ESP shape is
      # .25:13356 ([General][Xalak] "..."). None was seen carrying it.
      let(:prompt_text) { 'These instructions have only 1 uses remaining.  Study them again to proceed.' }
      let(:speech_quoting_prompt) { %(Mallory says, "#{prompt_text}") }
      let(:whisper_quoting_prompt) { %(Mallory whispers, "#{prompt_text}") }
      let(:esp_quoting_prompt) { %([General][Mallory] "#{prompt_text}") }
      let(:quoted_prompts) { [speech_quoting_prompt, whisper_quoting_prompt, esp_quoting_prompt] }

      it 'matches the real prompt lines and reads their uses count' do
        # 2026-11-03 game log:9162 (9 uses) and 2026-11-02 game log:8789 (1 uses).
        expect('[These instructions have only 9 uses remaining.  Study them again to proceed.]'[DRCC::STUDY_INSTRUCTIONS_AGAIN, :uses]).to eq('9')
        expect('[These instructions have only 1 uses remaining.  Study them again to proceed.]'[DRCC::STUDY_INSTRUCTIONS_AGAIN, :uses]).to eq('1')
      end

      it 'does not match the prompt quoted in speech, a whisper or ESP' do
        quoted_prompts.each do |line|
          expect(line).not_to match(DRCC::STUDY_INSTRUCTIONS_AGAIN), "matched #{line.inspect}"
        end
      end

      it 'does not take the quote as a prompt before the second study completes' do
        quoted_prompts.each do |line|
          sent.clear
          play(get_instructions   => [got_instructions],
               study_instructions => [study_again_with_five_uses, [line, *study_complete]],
               put_instructions   => [put_away])

          result = study(skip_exit: true)

          expect(sent).to eq([get_instructions, study_instructions, study_instructions, put_instructions]), "after #{line.inspect}"
          expect(result).to have_attributes(studied?: true, uses_left: 4, discarded?: false)
        end
      end

      it 'does not take the quoted uses count over the real prompt after it' do
        quoted_prompts.each do |line|
          sent.clear
          play(get_instructions   => [got_instructions],
               study_instructions => [[line, *study_again_with_five_uses], study_complete],
               put_instructions   => [put_away])

          result = study(skip_exit: true)

          expect(sent).to eq([get_instructions, study_instructions, study_instructions, put_instructions]), "after #{line.inspect}"
          expect(result).to have_attributes(studied?: true, uses_left: 4, discarded?: false)
        end
      end
    end

    it 'counts the toss line as a toss when the stream puts tags or spaces before it' do
      # Code-derived prefix: the logs strip tags, so this is the
      # (?:<[^>]*>|\s)* prefix DRParser allows (drparser.rb StatLine), not a
      # seen line. The toss text is .25:30352.
      tagged_toss = "<pushBold/>  #{study_complete_then_tossed.last}"
      play(get_instructions   => [got_instructions],
           study_instructions => [study_again_with_five_uses, [*study_complete, tagged_toss]],
           put_instructions   => [put_away])

      expect(study).to have_attributes(studied?: true, uses_left: 0, discarded?: true)
      expect(sent).not_to include(put_instructions)
    end

    it 'does not count a "1 uses" prompt as a toss when the study after it gets no reply' do
      play(get_instructions   => [got_instructions],
           study_instructions => [study_again_with_one_use, ambient_only],
           put_instructions   => [put_away])

      expect(study(skip_exit: true)).to have_attributes(studied?: false, uses_left: 1, discarded?: false)
      expect(sent.last).to eq(put_instructions)
    end

    it 'reports no uses count when the game gives none' do
      # Code-derived: no log shows instructions that do not wear out; this
      # transcript is the remedy one without the count prompt.
      play(get_instructions   => [got_instructions],
           study_instructions => [study_complete],
           put_instructions   => [put_away])

      expect(study).to have_attributes(studied?: true, uses_left: nil, discarded?: false)
      expect(sent).to eq([get_instructions, study_instructions, put_instructions])
    end

    it 'keeps the count from an earlier prompt when a later prompt has none' do
      # Code-derived: the logs show one prompt per set; a second, bare prompt is hypothetical.
      play(get_instructions   => [got_instructions],
           study_instructions => [study_again_with_five_uses, ['Study them again to proceed.'], study_complete],
           put_instructions   => [put_away])

      expect(study.uses_left).to eq(4)
    end

    it 'reports no uses left after a toss even when the game gave no count' do
      # Code-derived: every toss in the logs follows a "1 uses" prompt (.25:30340).
      play(get_instructions   => [got_instructions],
           study_instructions => [study_complete_then_tossed],
           put_instructions   => [what_were_you_referring_to])

      expect(study).to have_attributes(studied?: true, uses_left: 0, discarded?: true)
    end

    it 'counts a bare "Study them again" prompt as a prompt' do
      # Code-derived: the prompt forge, sew, shape and tinker wait for, without
      # a count; no log shows it on its own.
      play(get_instructions   => [got_instructions],
           study_instructions => [['Study them again to proceed.'], study_complete],
           put_instructions   => [put_away])

      expect(study).to have_attributes(studied?: true, uses_left: nil)
      expect(sent.count(study_instructions)).to eq(2)
    end

    # The three endings of the study line in the November logs of 2023-2026
    # (ClickHouse log index, about 940,000 studies): the first nearly always,
    # the second 23 times in 2023, 54 in 2025 and twice in 2026, the third
    # (the .25:10821 line above) 40 times in 2025.
    [
      'completely understand all facets of the design.',
      'comprehend all but several minor details in the text.',
      "confidently discern most of the design's minutiae."
    ].each do |ending|
      context "when the study line ends #{ending.inspect}" do
        let(:study_line) { "You scan the liniment instructions with a glance and #{ending}" }

        it 'counts the study as complete' do
          play(get_instructions   => [got_instructions],
               study_instructions => [study_again_with_five_uses, [study_line, 'You now feel ready to begin the crafting process.', 'Roundtime: 7 sec.']],
               put_instructions   => [put_away])

          expect(study).to have_attributes(studied?: true, uses_left: 4, discarded?: false)
          expect(sent).to eq([get_instructions, study_instructions, study_instructions, put_instructions])
        end

        it 'is the line that completes it; a Roundtime line on its own is not' do
          expect(DRCC.send(:study_instructions_outcome, study_line)).to eq(:studied)
          expect(DRCC.send(:study_instructions_outcome, 'Roundtime: 7 sec.')).to eq(:timeout)
        end
      end
    end

    # Game lag (DragonRealms, 2026-11-12): the server went quiet for about
    # 3.5 minutes, then ran the queued commands in order and sent their
    # replies at once, so a reply to a command sent before the study can be
    # the first line after it. Here a late "Roundtime: 8 sec." comes first;
    # bput, waiting for the study's line, must read past it.
    context 'when a late Roundtime from an earlier command arrives before the study reply' do
      let(:late_roundtime) { 'Roundtime: 8 sec.' }

      it 'is no completed study when the study itself then gets no reply' do
        play(get_instructions   => [got_instructions],
             study_instructions => [[late_roundtime, *ambient_only]],
             put_instructions   => [put_away])

        expect(study(skip_exit: true)).to have_attributes(studied?: false, uses_left: nil, discarded?: false)
        expect(Lich::Messaging).to have_received(:msg).with('bold', 'DRCC: No reply to studying liniment instructions.')
        expect(drc).to have_received(:beep)
        expect(sent.last).to eq(put_instructions)
      end

      it 'stops the script without skip_exit, after putting the instructions away' do
        play(get_instructions   => [got_instructions],
             study_instructions => [[late_roundtime]],
             put_instructions   => [put_away])

        expect { study }.to raise_error(SystemExit)
        expect(sent.last).to eq(put_instructions)
      end

      it 'still studies again when the "Study them again" prompt follows it' do
        play(get_instructions   => [got_instructions],
             study_instructions => [[late_roundtime, *study_again_with_five_uses], study_complete],
             put_instructions   => [put_away])

        expect(study).to have_attributes(studied?: true, uses_left: 4, discarded?: false)
        expect(sent).to eq([get_instructions, study_instructions, study_instructions, put_instructions])
      end

      it 'reports not holding when that follows it' do
        play(get_instructions   => [got_instructions],
             study_instructions => [[late_roundtime, 'You must be holding the instructions to study them.']],
             put_instructions   => [put_away])

        expect(study(skip_exit: true)).to have_attributes(studied?: false)
        expect(Lich::Messaging).to have_received(:msg).with('bold', 'DRCC: Not holding liniment instructions to study.')
      end

      it 'counts the study once its own line follows it' do
        play(get_instructions   => [got_instructions],
             study_instructions => [[late_roundtime, *study_complete]],
             put_instructions   => [put_away])

        expect(study).to have_attributes(studied?: true, uses_left: nil, discarded?: false)
        expect(drc).not_to have_received(:beep)
      end

      # The study's Roundtime and the toss line now both come after the line
      # bput returned on; waitrt? lets the Flag see the toss.
      it 'still sees the toss after the last use' do
        play(get_instructions   => [got_instructions],
             study_instructions => [study_again_with_one_use, [late_roundtime, *study_complete_then_tossed]],
             put_instructions   => [what_were_you_referring_to])

        expect(study).to have_attributes(studied?: true, uses_left: 0, discarded?: true)
        expect(sent).to eq([get_instructions, study_instructions, study_instructions])
        expect(watched_flags).to be_empty
      end
    end

    it "does not take another player's speech quoting the study line for the study" do
      quoted = 'Mahtra says, "You scan the liniment instructions with a glance and completely understand all facets of the design."'
      play(get_instructions   => [got_instructions],
           study_instructions => [[quoted, *ambient_only]],
           put_instructions   => [put_away])

      expect(study(skip_exit: true)).to have_attributes(studied?: false)
    end

    it 'gets the instructions from the bag when bag_items lists them' do
      get_from_bag = "get my liniment instructions from my botanist's toolbag"
      play(get_from_bag       => [got_instructions],
           study_instructions => [study_again_with_five_uses, study_complete],
           put_instructions   => [put_away])

      study(bag_items: ['liniment instructions'])

      expect(sent.first).to eq(get_from_bag)
    end

    context 'when the game keeps asking for another study' do
      before do
        play(get_instructions   => [got_instructions],
             study_instructions => [study_again_with_five_uses],
             put_instructions   => [put_away])
      end

      it 'stops studying after STUDY_INSTRUCTIONS_MAX_STUDIES studies and returns the failure with skip_exit' do
        result = study(skip_exit: true)

        expect(sent.count(study_instructions)).to eq(DRCC::STUDY_INSTRUCTIONS_MAX_STUDIES)
        expect(result).to have_attributes(studied?: false, uses_left: 5, discarded?: false)
        expect(Lich::Messaging).to have_received(:msg)
          .with('bold', 'DRCC: Still told to study liniment instructions again after 3 studies.')
        expect(drc).to have_received(:beep)
      end

      it 'puts the instructions away before stopping the script without skip_exit' do
        expect { study }.to raise_error(SystemExit)

        expect(sent.last).to eq(put_instructions)
        expect(watched_flags).to be_empty
      end
    end

    context 'when the study gets no reply it waits for' do
      before do
        play(get_instructions   => [got_instructions],
             study_instructions => [ambient_only],
             put_instructions   => [put_away])
      end

      it 'does not study again, puts the instructions away and returns the failure with skip_exit' do
        result = study(skip_exit: true)

        expect(sent).to eq([get_instructions, study_instructions, put_instructions])
        expect(result).to have_attributes(studied?: false, uses_left: nil, discarded?: false)
        expect(Lich::Messaging).to have_received(:msg).with('bold', 'DRCC: No reply to studying liniment instructions.')
      end

      it 'stops the script without skip_exit' do
        expect { study }.to raise_error(SystemExit)
      end
    end

    it 'keeps the uses count when the second study times out' do
      play(get_instructions   => [got_instructions],
           study_instructions => [study_again_with_five_uses, ambient_only],
           put_instructions   => [put_away])

      expect(study(skip_exit: true)).to have_attributes(studied?: false, uses_left: 5)
    end

    context 'when the study cannot find the instructions' do
      before do
        # Code-derived for a study: .26:60708 is the GET reply to missing instructions.
        play(get_instructions   => [got_instructions],
             study_instructions => [what_were_you_referring_to],
             put_instructions   => [put_away])
      end

      it 'puts away the instructions the GET got and returns the failure with skip_exit' do
        result = study(skip_exit: true)

        expect(sent).to eq([get_instructions, study_instructions, put_instructions])
        expect(result).to have_attributes(studied?: false, uses_left: nil, discarded?: false)
        expect(Lich::Messaging).to have_received(:msg).with('bold', 'DRCC: Could not find liniment instructions to study.')
      end

      it 'puts the instructions away before stopping the script without skip_exit' do
        expect { study }.to raise_error(SystemExit)
        expect(sent).to eq([get_instructions, study_instructions, put_instructions])
      end
    end

    context 'when the study says the instructions must be held' do
      before do
        # Real reply to `study instruc` in a 2026-11 enchanting log.
        play(get_instructions   => [got_instructions],
             study_instructions => [['You must be holding the instructions to study them.']],
             put_instructions   => [put_away])
      end

      it 'reports not holding at once, without waiting out a timeout, and puts the instructions away' do
        result = study(skip_exit: true)

        expect(sent).to eq([get_instructions, study_instructions, put_instructions])
        expect(result).to have_attributes(studied?: false, uses_left: nil, discarded?: false)
        expect(Lich::Messaging).to have_received(:msg).with('bold', 'DRCC: Not holding liniment instructions to study.')
        expect(Lich::Messaging).not_to have_received(:msg).with('bold', 'DRCC: No reply to studying liniment instructions.')
      end
    end

    context 'when the study says the instructions are not in hand' do
      before do
        # Code-derived for a study: .25:10805 is the reply to `turn my book` without the book in hand.
        play(get_instructions   => [got_instructions],
             study_instructions => [["But you're not holding it."]],
             put_instructions   => [put_away])
      end

      it 'puts away the instructions the GET got and returns the failure with skip_exit' do
        result = study(skip_exit: true)

        expect(sent).to eq([get_instructions, study_instructions, put_instructions])
        expect(result).to have_attributes(studied?: false, uses_left: nil, discarded?: false)
        expect(Lich::Messaging).to have_received(:msg).with('bold', 'DRCC: Not holding liniment instructions to study.')
      end

      it 'puts the instructions away before stopping the script without skip_exit' do
        expect { study }.to raise_error(SystemExit)
        expect(sent).to eq([get_instructions, study_instructions, put_instructions])
      end
    end

    context 'when the instructions are missing' do
      before do
        play(get_instructions => [what_were_you_referring_to])
      end

      it 'stops the script on the GET failure without studying' do
        expect { study }.to raise_error(SystemExit)

        expect(sent).to eq([get_instructions])
        expect(watched_flags).to be_empty
      end

      it 'returns without studying when skip_exit is set, reporting the GET failure once' do
        result = study(skip_exit: true)

        expect(sent).to eq([get_instructions])
        expect(result).to have_attributes(studied?: false, uses_left: nil, discarded?: false)
        expect(Lich::Messaging).to have_received(:msg).with('bold', 'DRCC: You seem to be missing: liniment instructions').once
        expect(Lich::Messaging).not_to have_received(:msg).with('bold', /to study/)
        expect(drc).to have_received(:beep).once
      end
    end

    context 'when the GET gets no reply and the instructions are not in hand' do
      before do
        play(get_instructions => [ambient_only])
      end

      it 'stops the script without skip_exit, since crafting cannot start' do
        expect { study }.to raise_error(SystemExit)

        expect(Lich::Messaging).to have_received(:msg).with('bold', 'DRCC: Could not get liniment instructions to study.')
        expect(sent).to eq([get_instructions])
      end

      it 'returns without studying when skip_exit is set' do
        expect(study(skip_exit: true)).to have_attributes(studied?: false, uses_left: nil, discarded?: false)
        expect(sent).to eq([get_instructions])
      end
    end

    context 'when the bag refuses the instructions' do
      it 'still reports the study, after trying the other bag' do
        play(get_instructions   => [got_instructions],
             study_instructions => [study_again_with_five_uses, study_complete],
             # Code-derived: stow_crafting_item's PUT_BAG_CANT_THERE; no log shows it.
             put_instructions   => [["You can't put that there."]])

        result = study

        expect(result).to have_attributes(studied?: true, uses_left: 4, discarded?: false)
        expect(sent.last).to eq("put my liniment instructions in my other botanist's toolbag")
      end
    end

    context 'when the name is nil or blank' do
      let(:belt) { { 'name' => 'grass toolstrap', 'items' => %w[stamp bowl] } }

      [nil, '', '   '].each do |blank|
        it "raises ArgumentError for #{blank.inspect} before sending anything, belt or not" do
          allow(drc).to receive(:bput) { |command, *| sent << command }

          expect { DRCC.study_instructions(blank, "botanist's toolbag", nil, nil, true) }.to raise_error(ArgumentError)
          expect { DRCC.study_instructions(blank, "botanist's toolbag", nil, belt, true) }.to raise_error(ArgumentError)
          expect(sent).to be_empty
          expect(flags[discard_flag]).to be_nil
        end
      end
    end

    it 'deletes its discard flag when the study raises' do
      play(get_instructions => [got_instructions])
      allow(drc).to receive(:bput).with(study_instructions, any_args).and_raise(ThreadError, 'killed mid-study')

      expect { study }.to raise_error(ThreadError, 'killed mid-study')
      expect(watched_flags).to be_empty
    end
  end
end
