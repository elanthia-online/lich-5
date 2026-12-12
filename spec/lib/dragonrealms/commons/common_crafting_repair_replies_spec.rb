# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'tmpdir'
require 'fileutils'
require 'common/setup_files'
require 'common/gameobj'
require 'dragonrealms/commons/common'
require 'dragonrealms/commons/common-items'
require 'dragonrealms/commons/common-travel'
require 'dragonrealms/commons/common-crafting'

# DRCC.repair_replies: the repair-reply loader dr-scripts' workorders.lic and
# taskmaster.lic each carry a copy of (complete_repair_replies and friends).
# get_data and get_shipped_data run through a real SetupFiles over a
# temporary scripts directory, so a data/custom copy shadows the shipped
# file exactly as it does in game, and the shipped read really goes past it.
# The examples port the loader cases of dr-scripts spec/workorders_spec.rb
# and spec/taskmaster_spec.rb, plus stale-copy and bad-pattern cases.
RSpec.describe Lich::DragonRealms::DRCC do
  # The repair_replies block of dr-scripts data/base-crafting.yaml
  # (26588b96, 2026-11-21), comments dropped, anchors and aliases kept.
  shipped_yaml = <<~'YAML'
    repair_replies:
      quote: &repair_quote 'cost [\d,]+ \w+ to repair.*give it to me again'
      prompt: &repair_prompt give it to me again
      offered:
        - "I don't repair those here"
        - "I don't work on those here"
        - What is it
        - "There isn't a scratch on that"
        - "Lucky for you!  That isn't damaged!"
        - *repair_quote
        - *repair_prompt
        - I will not
        - "I can't fix those.  They only have so many uses and then you must buy another."
      declined:
        - scratch
        - "isn't damaged"
        - I will not
        - They only have so many uses
      ticket: repair ticket
      need_coin: more coin
      ready: should be ready by now
      not_ready: Looking at the
      ticket_handed:
        - ^You hand
        - takes your ticket
      ticket_not_taken:
        - almost done
        - "isn't gonna be done"
        - not ready yet
        - ^What is it
  YAML

  let(:shipped_yaml) { shipped_yaml }
  let(:shipped) { YAML.unsafe_load(shipped_yaml)['repair_replies'] }
  let(:every_key) { 'quote, prompt, offered, declined, ticket, need_coin, ready, not_ready, ticket_handed, ticket_not_taken' }

  let(:root) { Dir.mktmpdir('repair-replies') }
  let(:data_dir) { File.join(root, 'data') }
  let(:custom_dir) { File.join(data_dir, 'custom') }
  let(:setup_files) { Lich::Common::SetupFiles.new }

  # Writes scripts/data/base-crafting.yaml (the shipped file).
  def ship(text)
    File.write(File.join(data_dir, 'base-crafting.yaml'), text)
  end

  # Writes scripts/data/custom/base-crafting.yaml holding +replies+ as its
  # repair_replies (a user's copy, which get_data reads in place of the
  # shipped file).
  def custom_copy(replies)
    FileUtils.mkdir_p(custom_dir)
    File.write(File.join(custom_dir, 'base-crafting.yaml'), { 'repair_replies' => replies, 'stock' => {} }.to_yaml)
  end

  # Writes a data/custom copy from before repair_replies was added.
  def custom_copy_without_replies
    FileUtils.mkdir_p(custom_dir)
    File.write(File.join(custom_dir, 'base-crafting.yaml'), { 'stock' => { 'bronze' => { 'stock-volume' => 5 } } }.to_yaml)
  end

  before do
    stub_const('SCRIPT_DIR', root)
    FileUtils.mkdir_p(data_dir)
    ship(shipped_yaml)
    allow(described_class).to receive(:get_data) { |type| setup_files.get_data(type) }
    allow(described_class).to receive(:get_shipped_data) { |type| setup_files.get_shipped_data(type) }
    allow(Lich::Messaging).to receive(:msg)
  end

  after { FileUtils.remove_entry(root, true) }

  describe 'when the data in use has every reply' do
    it "returns the shipped file's replies whole through get_data, says nothing, and never reads past it" do
      expect(described_class.repair_replies).to eq(shipped)

      expect(described_class).not_to have_received(:get_shipped_data)
      expect(Lich::Messaging).not_to have_received(:msg)
    end

    it "returns a data/custom copy's own usable replies, even reworded ones, untouched" do
      reworded = shipped.merge('quote' => 'cost [\d,]+ \w+ to repair.*bring it back', 'need_coin' => 'more coin|have the coin for that')
      custom_copy(reworded)

      expect(described_class.repair_replies).to eq(reworded)
      expect(described_class).not_to have_received(:get_shipped_data)
    end
  end

  describe 'when a data/custom copy is stale' do
    it 'takes every reply from the shipped file, past the copy, and says so once with the default DRCC label' do
      custom_copy_without_replies

      expect(described_class.repair_replies).to eq(shipped)
      expect(Lich::Messaging).to have_received(:msg).with('bold', "DRCC: data/custom/base-crafting.yaml has no usable repair_replies #{every_key} (a copy from before they were added?); using the shipped data/base-crafting.yaml's. Update that copy.").once
    end

    it "puts the caller's label in front of the message, so a script's own wording only changes its prefix" do
      custom_copy_without_replies

      described_class.repair_replies(label: 'WorkOrders')

      expect(Lich::Messaging).to have_received(:msg).with('bold', "WorkOrders: data/custom/base-crafting.yaml has no usable repair_replies #{every_key} (a copy from before they were added?); using the shipped data/base-crafting.yaml's. Update that copy.").once
    end

    # A hand-edited copy whose repair_replies is a list, a pattern, a number
    # or empty has no usable key: every reply comes from the shipped file,
    # rather than a TypeError or NoMethodError at the first lookup.
    [['quote', 'prompt'], 'quote', 5, nil].each do |copy|
      it "takes every reply from the shipped file when the copy's repair_replies is not a mapping (#{copy.inspect})" do
        custom_copy(copy)

        expect(described_class.repair_replies).to eq(shipped)
        expect(Lich::Messaging).to have_received(:msg).with('bold', /\ADRCC: data\/custom\/base-crafting\.yaml has no usable repair_replies #{every_key} \(/).once
      end
    end

    it 'takes from the shipped file only the keys the copy lacks, keeping its own' do
      # A copy from the first version of repair_replies: no prompt and no
      # ticket replies; its quote, changed to match the cost alone, is kept.
      copy = shipped.except('prompt', 'ticket_handed', 'ticket_not_taken').merge('quote' => 'cost [\d,]+ \w+ to repair')
      custom_copy(copy)

      replies = described_class.repair_replies

      expect(replies).to eq(copy.merge(shipped.slice('prompt', 'ticket_handed', 'ticket_not_taken')))
      expect(replies['quote']).to eq('cost [\d,]+ \w+ to repair')
      expect(Lich::Messaging).to have_received(:msg).with('bold', /no usable repair_replies prompt, ticket_handed, ticket_not_taken \(/).once
    end

    it 'takes the shipped value for a key of the wrong kind: declined one string, ticket a list' do
      custom_copy(shipped.merge('declined' => 'scratch', 'ticket' => ['repair ticket']))

      replies = described_class.repair_replies

      expect(replies.values_at('declined', 'ticket')).to eq(shipped.values_at('declined', 'ticket'))
      expect(Lich::Messaging).to have_received(:msg).with('bold', /no usable repair_replies declined, ticket \(/).once
    end

    it 'takes the shipped value for an empty list or an empty pattern (offered none, ready blank)' do
      # An empty offered would give with no pattern to answer it (bput waits
      # out its 15 s); an empty ready matches every look.
      custom_copy(shipped.merge('offered' => [], 'ready' => ''))

      expect(described_class.repair_replies.values_at('offered', 'ready')).to eq(shipped.values_at('offered', 'ready'))
      expect(Lich::Messaging).to have_received(:msg).with('bold', /no usable repair_replies offered, ready \(/).once
    end
  end

  describe 'bad patterns' do
    it 'takes the shipped value for a pattern that is not a valid regexp, rather than a RegexpError at bput' do
      custom_copy(shipped.merge('need_coin' => 'more coin ('))

      expect(described_class.repair_replies['need_coin']).to eq('more coin')
      expect(Lich::Messaging).to have_received(:msg).with('bold', /no usable repair_replies need_coin \(/).once
    end

    it 'takes the shipped list when one entry of a list is a broken pattern, even with the others fine' do
      custom_copy(shipped.merge('ticket_handed' => ['^You hand', 'takes your [ticket']))

      expect(described_class.repair_replies['ticket_handed']).to eq(['^You hand', 'takes your ticket'])
      expect(Lich::Messaging).to have_received(:msg).with('bold', /no usable repair_replies ticket_handed \(/).once
    end

    it 'takes the shipped list when a list holds something other than a string, or an empty string' do
      custom_copy(shipped.merge('declined' => ['scratch', 5], 'ticket_not_taken' => ['almost done', '']))

      expect(described_class.repair_replies.values_at('declined', 'ticket_not_taken')).to eq(shipped.values_at('declined', 'ticket_not_taken'))
      expect(Lich::Messaging).to have_received(:msg).with('bold', /no usable repair_replies declined, ticket_not_taken \(/).once
    end

    it 'takes the shipped value for a pattern that is a number, a Symbol or nil' do
      custom_copy(shipped.merge('ticket' => 5, 'ready' => :ready, 'not_ready' => nil))

      expect(described_class.repair_replies.values_at('ticket', 'ready', 'not_ready')).to eq(['repair ticket', 'should be ready by now', 'Looking at the'])
    end
  end

  describe 'when the shipped file cannot fill the gaps' do
    unusable = 'tools are not left for repair or collected. Update dr-scripts.'

    it 'gives nil and says once which keys the shipped file lacks too' do
      custom_copy_without_replies
      ship(shipped_yaml.sub("  declined:\n    - scratch\n    - \"isn't damaged\"\n    - I will not\n    - They only have so many uses\n", "  declined: scratch\n"))

      expect(described_class.repair_replies(label: 'WorkOrders')).to be_nil
      expect(Lich::Messaging).to have_received(:msg).with('bold', "WorkOrders: base-crafting.yaml has no usable repair_replies #{every_key}, and the shipped data/base-crafting.yaml has none for declined; #{unusable}").once
    end

    {
      'the shipped file is missing'            => ->(spec) { File.delete(File.join(spec.data_dir, 'base-crafting.yaml')) },
      'the shipped file has no repair_replies' => ->(spec) { spec.ship("stock: {}\n") },
      'the shipped file is not a mapping'      => ->(spec) { spec.ship("- 1\n- 2\n") },
      'the shipped file is empty'              => ->(spec) { spec.ship('') },
      'the shipped file cannot be parsed'      => ->(spec) { spec.ship("repair_replies:\n  quote: [unclosed\n") }
    }.each do |title, break_shipped|
      it "gives nil and says once that every key is missing when #{title}" do
        custom_copy_without_replies
        break_shipped.call(self)

        expect(described_class.repair_replies).to be_nil
        expect(Lich::Messaging).to have_received(:msg).with('bold', /\ADRCC: base-crafting\.yaml has no usable repair_replies #{every_key}, and the shipped data\/base-crafting\.yaml has none for #{every_key}; #{Regexp.escape(unusable)}\z/).once
      end
    end

    it "also shows SetupFiles' parse-error report when the shipped file cannot be parsed, and nothing like it when the file is missing" do
      custom_copy_without_replies
      ship("repair_replies:\n  quote: [unclosed\n")
      described_class.repair_replies
      File.delete(File.join(data_dir, 'base-crafting.yaml'))
      described_class.repair_replies

      expect(Lich::Messaging).to have_received(:msg).with('bold', '*** ERROR PARSING YAML FILE ***').once
    end

    it 'still says which keys are missing when the custom copy has some and the shipped file has none' do
      custom_copy(shipped.except('prompt'))
      ship("stock: {}\n")

      expect(described_class.repair_replies).to be_nil
      expect(Lich::Messaging).to have_received(:msg).with('bold', "DRCC: base-crafting.yaml has no usable repair_replies prompt, and the shipped data/base-crafting.yaml has none for prompt; #{unusable}").once
    end
  end

  describe 'reading the shipped file' do
    it 'reads a shipped file that also holds a Date, which only a permissive load reads (as get_data reads it)' do
      custom_copy_without_replies
      ship(shipped_yaml + "added_on: 2026-11-21\n")

      expect(described_class.repair_replies).to eq(shipped)
    end

    it 'reads a shipped file saved with a UTF-8 byte order mark (control: Psych also skips one)' do
      custom_copy_without_replies
      ship([0xFEFF].pack('U') + shipped_yaml)

      expect(described_class.repair_replies).to eq(shipped)
    end

    it 'reads the shipped file afresh on each call, so an update mid-session is picked up (callers memoize per run)' do
      custom_copy_without_replies
      described_class.repair_replies
      ship(shipped_yaml.sub('need_coin: more coin', 'need_coin: more coin|have the coin for that'))

      expect(described_class.repair_replies['need_coin']).to eq('more coin|have the coin for that')
    end
  end

  describe 'the key lists' do
    it 'names the ten keys the scripts read, four of them lists' do
      expect(described_class::REPAIR_REPLY_KEYS).to eq(%w[quote prompt offered declined ticket need_coin ready not_ready ticket_handed ticket_not_taken])
      expect(described_class::REPAIR_REPLY_LISTS).to eq(%w[offered declined ticket_handed ticket_not_taken])
      expect(described_class::REPAIR_REPLY_LISTS - described_class::REPAIR_REPLY_KEYS).to be_empty
    end

    it 'is frozen' do
      expect(described_class::REPAIR_REPLY_KEYS).to be_frozen
      expect(described_class::REPAIR_REPLY_LISTS).to be_frozen
    end
  end
end
