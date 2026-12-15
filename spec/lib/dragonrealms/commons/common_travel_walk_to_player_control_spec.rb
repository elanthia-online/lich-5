# frozen_string_literal: true

require_relative '../../../spec_helper'

require File.join(LIB_DIR, 'dragonrealms', 'commons', 'common-travel.rb')

DRCT = Lich::DragonRealms::DRCT unless defined?(DRCT)

# walk_to leaves the player in control of go2: a paused go2 is never
# replaced, paused time is not stall time, and walk_to only ever stops the
# go2 it started (#2654, #2656).
module WalkToPlayerControlSpec
  # A go2 script: pausable, and gone from the registry once killed.
  FakeGo2 = Struct.new(:registry, :paused, :kills) do
    def paused? = paused

    def kill
      self.kills += 1
      registry.delete(self)
    end
  end
end

RSpec.describe DRCT, '.walk_to and player control of go2' do
  let(:registry) { [] }
  let(:started) { [] }
  let(:world) { { clock: 0.0, room: 100, title: '[Room 1]', passes: 0 } }
  # Whether each go2 walk_to starts begins paused (the player pauses it at
  # once with ;pause go2 or a bare ;pause).
  let(:start_paused) { false }
  # Runs at every `pause` in walk_to, after the clock advances: the game and
  # the player acting between passes of walk_to's travel loop.
  let(:on_pass) { ->(_world) {} }

  def go2(paused: false)
    WalkToPlayerControlSpec::FakeGo2.new(registry, paused, 0).tap { |g| registry << g }
  end

  # The character arrives in the target room and +g+ exits.
  def arrive(g)
    world[:room] = 200
    world[:title] = '[Room 200]'
    registry.delete(g)
  end

  # The game text for flag +base+ arrives: sets the flag walk_to registered
  # under its own key (travel-engaged#N). Fails if walk_to registered none,
  # so an example can never pass without the flag being set.
  def game_says(base)
    keys = Flags.matchers.keys.grep(/\A#{Regexp.escape(base)}#\d+\z/)
    raise "walk_to registered no #{base} flag" if keys.empty?

    keys.each { |key| Flags[key] = true }
  end

  def retry_messages
    Lich::Messaging.messages.map { |m| m[:message] }.grep(/attempting again/)
  end

  before(:each) do
    Lich::Messaging.clear_messages!
    allow(DRC).to receive(:fix_standing)
    allow(DRC).to receive(:retreat)
    allow(DRC).to receive(:bput).with('open door', any_args).and_return('It is locked')
    allow(DRCT).to receive(:kill_script)
    allow(Script).to receive(:running) { registry.dup }
    allow(Script).to receive(:hidden).and_return([])
    allow(Script).to receive(:running?).and_return(false)
    allow(Script).to receive(:start_child) do
      started << go2(paused: start_paused)
      started.last
    end
    allow(Room).to receive(:current) { OpenStruct.new(id: world[:room]) }
    allow(XMLData).to receive(:room_description).and_return('An ordinary room.')
    allow(XMLData).to receive(:room_title) { world[:title] }
    allow(DRCT).to receive(:walk_to_clock) { world[:clock] }
    allow(DRCT).to receive(:pause) do |seconds = 0|
      world[:clock] += seconds.to_f
      world[:passes] += 1
      raise 'walk_to never finished' if world[:passes] > 20_000

      on_pass.call(world)
    end
  end

  after(:each) do
    # walk_to never uses the name-based kill_script on its go2.
    expect(DRCT).not_to have_received(:kill_script)
  end

  describe 'a go2 the player paused' do
    let(:start_paused) { true }

    # Unpauses the first go2 at +unpause_at+; it arrives 10 seconds later.
    # +while_paused+ runs on every pass while it is still paused.
    def unpause_at(unpause_at, while_paused: ->(_w) {})
      lambda do |w|
        first = started.first
        next unless registry.include?(first)

        if w[:clock] < unpause_at
          while_paused.call(w)
        else
          first.paused = false
          arrive(first) if w[:clock] >= unpause_at + 10
        end
      end
    end

    context 'for ten minutes, with the default retry' do
      let(:on_pass) { unpause_at(600) }

      it 'keeps the same go2, unstopped, and arrives with it once unpaused' do
        expect(DRCT.walk_to(200)).to be(true)
        expect(started.size).to eq(1)
        expect(started.first.kills).to eq(0)
        expect(retry_messages).to be_empty
      end
    end

    context 'for ten minutes, with restart_on_fail false' do
      let(:on_pass) { unpause_at(600) }

      it 'does not stop it either' do
        expect(DRCT.walk_to(200, false)).to be(true)
        expect(started.size).to eq(1)
        expect(started.first.kills).to eq(0)
      end
    end

    context 'while the character is engaged' do
      let(:on_pass) { unpause_at(30, while_paused: ->(_w) { game_says('travel-engaged') }) }

      it 'does not stop go2 or retreat, during the pause or after it' do
        expect(DRCT.walk_to(200)).to be(true)
        expect(DRC).not_to have_received(:retreat)
        expect(started.size).to eq(1)
        expect(started.first.kills).to eq(0)
      end
    end

    context 'when the game reports a closed shop door' do
      let(:on_pass) { unpause_at(30, while_paused: ->(_w) { game_says('travel-closed-shop') }) }

      it 'does not stop go2 or try the door, during the pause or after it' do
        expect(DRCT.walk_to(200)).to be(true)
        expect(DRC).not_to have_received(:bput)
        expect(started.size).to eq(1)
        expect(started.first.kills).to eq(0)
      end
    end
  end

  describe 'stall time' do
    context 'when go2 makes no progress, unpaused' do
      # The replacement go2 arrives on its first pass.
      let(:on_pass) do
        lambda do |w|
          next unless started.size == 2 && registry.include?(started.last)

          w[:replaced_at] = w[:clock]
          arrive(started.last)
        end
      end

      it 'replaces it, forced, just after WALK_TO_STALL_SECONDS' do
        expect(DRCT.walk_to(200)).to be(true)
        expect(started.size).to eq(2)
        expect(started.first.kills).to eq(1)
        expect(world[:replaced_at]).to be_between(DRCT::WALK_TO_STALL_SECONDS, DRCT::WALK_TO_STALL_SECONDS + 1)
        expect(Script).to have_received(:start_child).with('go2', '200', { force: true }).twice
      end
    end

    context 'when go2 is paused part of the way' do
      # 60 s unpaused, 600 s paused, 25 s unpaused, then arrival: 85 s of
      # unpaused time without progress, under WALK_TO_STALL_SECONDS.
      let(:on_pass) do
        lambda do |w|
          first = started.first
          next unless registry.include?(first)

          first.paused = w[:clock] >= 60 && w[:clock] < 660
          arrive(first) if w[:clock] >= 685
        end
      end

      it 'counts only the unpaused time' do
        expect(DRCT.walk_to(200)).to be(true)
        expect(started.size).to eq(1)
        expect(started.first.kills).to eq(0)
      end
    end

    context 'when the calling script itself is paused for an hour' do
      # One gap of an hour between passes (;pause all froze the caller),
      # then go2 arrives 80 s later. At most WALK_TO_MAX_TICK_SECONDS of the
      # hour counts.
      let(:on_pass) do
        lambda do |w|
          w[:clock] += 3600 if w[:passes] == 2
          arrive(started.first) if w[:clock] >= 3600 + 80 && registry.include?(started.first)
        end
      end

      it 'does not count the gap as stall time' do
        expect(DRCT.walk_to(200)).to be(true)
        expect(started.size).to eq(1)
        expect(started.first.kills).to eq(0)
      end
    end

    context 'when the room keeps changing' do
      let(:on_pass) do
        lambda do |w|
          w[:title] = "[Room #{w[:passes]}]"
          arrive(started.first) if w[:clock] >= 300 && registry.include?(started.first)
        end
      end

      it 'never replaces go2' do
        expect(DRCT.walk_to(200)).to be(true)
        expect(started.size).to eq(1)
      end
    end
  end

  describe 'with another go2 already running' do
    let!(:players_go2) { go2(paused: true) }

    context 'when its own go2 makes no progress' do
      let(:on_pass) { ->(_w) { arrive(started.last) if started.size == 2 && registry.include?(started.last) } }

      it 'stops only its own go2' do
        expect(DRCT.walk_to(200)).to be(true)
        expect(started.first.kills).to eq(1)
        expect(players_go2.kills).to eq(0)
        expect(registry).to include(players_go2)
      end
    end

    context 'at a closed shop door' do
      let(:on_pass) { ->(_w) { game_says('travel-closed-shop') } }

      it 'stops only its own go2' do
        expect(DRCT.walk_to(200)).to be(false)
        expect(started.first.kills).to eq(1)
        expect(players_go2.kills).to eq(0)
      end
    end

    context 'when the character is engaged' do
      let(:on_pass) do
        lambda do |_w|
          if started.size == 1
            game_says('travel-engaged')
          elsif registry.include?(started.last)
            arrive(started.last)
          end
        end
      end

      it 'stops only its own go2, retreats, and starts a new one' do
        expect(DRCT.walk_to(200)).to be(true)
        expect(started.first.kills).to eq(1)
        expect(players_go2.kills).to eq(0)
        expect(DRC).to have_received(:retreat).once
      end
    end
  end
end
