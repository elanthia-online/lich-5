# frozen_string_literal: true

require_relative '../../spec_helper'
require 'gemstone/group'

# Roster tracking from real game lines: a message behind an indicator tag,
# the joined indicator with nobody on the roster, and how often GROUP is sent.
RSpec.describe Lich::Gemstone::Group do
  GroupRosterPc = Struct.new(:id, :noun, :name) unless defined?(GroupRosterPc)

  let(:observer) { described_class::Observer }
  let(:oreh) { GroupRosterPc.new('-10467645', 'Oreh', 'Oreh') }
  let(:szan) { GroupRosterPc.new('-10974229', 'Szan', 'Szan') }
  let(:joined) { %(<indicator id='IconJOINED' visible='y'/>) }
  let(:sent) { [] }

  def link(pc, text = pc.name) = %(<a exist="#{pc.id}" noun="#{pc.noun}">#{text}</a>)

  def observe(line)
    match = observer.wants?(line)
    observer.consume(line.strip, match) if match
    match
  end

  around do |example|
    keys = %i[@@members @@leader @@checked @@status @@asked_at]
    saved = keys.to_h { |key| [key, described_class.class_variable_get(key)] }
    described_class.class_variable_set(:@@asked_at, nil)
    example.run
  ensure
    saved.each { |key, value| described_class.class_variable_set(key, value) }
  end

  before do
    allow(GameObj).to receive(:[]) { |id| [oreh, szan].find { |pc| pc.id == id } }
    out = sent
    stub_const("Lich::Gemstone::Game", Module.new { define_singleton_method(:_puts) { |line| out << line } })
    allow(described_class).to receive(:wait_until)
  end

  describe 'a message behind an indicator tag' do
    it 'removes a member who leaves while others stay' do
      described_class.refresh(oreh, szan)
      described_class.leader = :self
      described_class.checked = true

      expect(observe("#{joined}#{link(oreh)} leaves your group.\r\n")).to be_truthy
      expect(described_class._members).to eq([szan])
      expect(described_class.checked?).to be(true)
    end

    it 'removes a member you leave behind' do
      described_class.refresh(oreh, szan)
      expect(observe("You leave #{link(oreh)} behind.\r\n")).to be_truthy
      expect(described_class._members).to eq([szan])
    end

    it 'adds the first member to join, and the one you add' do
      described_class.refresh
      observe("#{joined}#{link(oreh)} joins your group.")
      observe("#{joined}You add #{link(szan)} to your group.")
      expect(described_class._members).to eq([oreh, szan])
    end

    it 'still reads the same messages with no tag in front' do
      described_class.refresh(oreh, szan)
      observe("#{link(oreh)} leaves your group.")
      expect(described_class._members).to eq([szan])
    end

    it 'does not take a tag alone, or an unrelated line behind one, for a group message' do
      expect(observer.wants?(joined)).to be_falsey
      expect(observer.wants?("#{joined}You feel more refreshed.")).to be_falsey
    end
  end

  describe 'the joined indicator with nobody on the roster' do
    it 'marks the group unverified when the last member leaves as you stay joined' do
      described_class.refresh(oreh)
      described_class.leader = :self
      described_class.checked = true

      observe("#{joined}#{link(oreh)} leaves your group.")

      expect(described_class._members).to be_empty
      expect(described_class.checked?).to be(false)
    end

    it 'leaves a verified group alone while somebody is on the roster' do
      described_class.refresh(szan)
      described_class.checked = true
      observe("#{joined}#{link(oreh)} joins your group.")
      expect(described_class.checked?).to be(true)
    end
  end

  describe 'the indicator going off' do
    it 'empties the group in either quoting' do
      [%(<indicator id='IconJOINED' visible='n'/>You leave #{link(oreh, "Oreh's")} group.),
       %(<indicator id="IconJOINED" visible="n"/><spell>None</spell>)].each do |line|
        described_class.refresh(oreh)
        described_class.leader = oreh
        observe(line)
        expect(described_class._members).to be_empty
        expect(described_class.leader).to eq(:self)
      end
    end
  end

  describe 'asking the game' do
    it 'sends GROUP once for many readers while no answer comes, and again after the gap' do
      described_class.refresh(oreh)
      described_class.checked = false
      start = Time.now
      allow(Time).to receive(:now).and_return(start)

      5.times { expect(described_class.members).to eq([oreh]) }
      expect(sent).to eq(["<c>group\r\n"])

      allow(Time).to receive(:now).and_return(start + described_class::ASK_GAP - 1)
      described_class.members
      expect(sent.size).to eq(1)

      allow(Time).to receive(:now).and_return(start + described_class::ASK_GAP)
      described_class.members
      expect(sent.size).to eq(2)
    end

    it 'sends nothing while the group is verified' do
      described_class.refresh(oreh)
      described_class.checked = true
      expect(described_class.members).to eq([oreh])
      expect(described_class.open?).to be(described_class.status == :open)
      expect(sent).to be_empty
    end

    it 'keeps the roster when the game does not answer a reader, and clears it for an explicit check' do
      described_class.refresh(oreh)
      described_class.checked = false
      expect(described_class.members).to eq([oreh])

      expect(described_class.check).to eq([])
      expect(sent.size).to eq(2)
    end

    it 'takes the answer that arrives: the roster, then the status line verifies it' do
      described_class.refresh
      described_class.checked = false
      allow(described_class).to receive(:wait_until) do
        observe("You are leading #{link(oreh)}, #{link(szan)}.")
        observe('Your group status is currently open.  You may be joined or taken into another group by the actions of another player.')
      end

      expect(described_class.members).to eq([oreh, szan])
      expect(described_class.checked?).to be(true)
      described_class.members
      expect(sent.size).to eq(1)
    end

    it 'lets one thread ask while another waits for that answer' do
      described_class.refresh
      described_class.checked = false
      gate = Queue.new
      allow(described_class).to receive(:wait_until) do
        gate.pop
        described_class.checked = true
      end
      first = Thread.new { described_class.ask }
      sleep 0.05 until sent.size == 1
      second = Thread.new { described_class.ask }
      sleep 0.05
      gate << :answer
      expect([first.value, second.value]).to eq([true, true])
      expect(sent.size).to eq(1)
    end
  end
end
