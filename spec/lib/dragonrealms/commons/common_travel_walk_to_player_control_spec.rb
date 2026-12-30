# frozen_string_literal: true

require_relative '../../../spec_helper'

require File.join(LIB_DIR, 'dragonrealms', 'commons', 'common-travel.rb')
require File.join(LIB_DIR, 'common', 'client_commands.rb')

DRCT = Lich::DragonRealms::DRCT unless defined?(DRCT)

# walk_to leaves the player in control of go2: a paused go2 is never
# replaced, paused time is not stall time, walk_to only ever stops the go2 it
# started, and a go2 the player kills stays dead (#2654, #2656, #2657).
module WalkToPlayerControlSpec
  # The production ;command table. Loaded per example (see the #2657 group)
  # so the player's ;kill runs the real handlers whatever other examples
  # published before. Unlike global_defs.rb it defines no top-level methods,
  # so it is safe to load in-process.
  BUILTINS = File.join(LIB_DIR, 'common', 'client_commands', 'builtins.rb')

  # A go2 script: pausable, and gone from the registry once killed. It
  # carries the two attributes the player's ;kill sets on a real Script
  # (killed_externally, kill_source). A +lingers+ go2 stays in the registry
  # after kill until the example removes it, as a real go2 does while its
  # cleanup runs.
  FakeGo2 = Struct.new(:registry, :paused, :kills, :killed_externally, :kill_source, :lingers) do
    def name = 'go2'

    def paused? = paused

    def kill
      self.kills += 1
      registry.delete(self) unless lingers
    end
  end

  # The script that called walk_to, listed before its go2 as in Lich (go2
  # starts later). Only here so a bare ;kill has an older script to skip.
  CallerScript = Struct.new(:name, :kills) do
    def paused? = false

    def kill
      self.kills += 1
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

  def go2(paused: false, lingers: false)
    WalkToPlayerControlSpec::FakeGo2.new(registry, paused, 0, false, nil, lingers).tap { |g| registry << g }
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

  def killed_messages
    Lich::Messaging.messages.map { |m| m[:message] }.grep(/go2 was killed/)
  end

  # The player types +;<cmd>+: the production ;command table handles it.
  def player_types(cmd)
    expect(Lich::Common::ClientCommands.dispatch(cmd)).to be(true)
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

  describe 'a go2 killed from outside walk_to (#2657)' do
    # Publishes the real ;command table for the example, then puts back
    # whatever table and lich char were there before.
    around(:each) do |example|
      published = Lich::Common::ClientCommands.commands
      previous_char = $clean_lich_char
      $clean_lich_char = ';'
      load WalkToPlayerControlSpec::BUILTINS
      example.run
    ensure
      $clean_lich_char = previous_char
      Lich::Common::ClientCommands.instance_variable_set(:@commands, published)
    end

    # walk_to ended without starting another go2 or logging a retry.
    def expect_walk_ended_by_kill
      expect(started.size).to eq(1)
      expect(Script).to have_received(:start_child).once
      expect(retry_messages).to be_empty
      expect(killed_messages).to eq(['DRCT: go2 was killed before reaching room 200, not trying again.'])
    end

    context 'when the player types ;kill go2 mid-walk' do
      let(:on_pass) { ->(w) { player_types('kill go2') if w[:passes] == 3 } }

      it 'returns false and starts no new go2' do
        expect(DRCT.walk_to(200)).to be(false)
        expect_walk_ended_by_kill
        expect(started.first.kills).to eq(1)
      end

      it 'marks go2 as killed by the player, for its exit message' do
        DRCT.walk_to(200)
        expect(started.first.killed_externally).to be(true)
        expect(started.first.kill_source).to eq([';kill go2'])
      end
    end

    context 'when the player types a bare ;kill while go2 is the newest script' do
      let!(:caller_script) { WalkToPlayerControlSpec::CallerScript.new('hunting-buddy', 0).tap { |c| registry << c } }
      let(:on_pass) { ->(w) { player_types('k') if w[:passes] == 3 } }

      it 'kills go2, not the caller, and walk_to starts no new go2' do
        expect(DRCT.walk_to(200)).to be(false)
        expect_walk_ended_by_kill
        expect(caller_script.kills).to eq(0)
        expect(started.first.kill_source).to eq([';k'])
      end
    end

    context 'when the player kills go2 while it is paused' do
      let(:start_paused) { true }
      let(:on_pass) { ->(w) { player_types('stop go2') if w[:passes] == 3 } }

      it 'returns false and starts no new go2' do
        expect(DRCT.walk_to(200)).to be(false)
        expect_walk_ended_by_kill
      end
    end

    context 'when the character is already in the room as the player kills go2' do
      let(:on_pass) do
        lambda do |w|
          next unless w[:passes] == 3

          w[:room] = 200
          player_types('kill go2')
        end
      end

      it 'returns true' do
        expect(DRCT.walk_to(200)).to be(true)
        expect(killed_messages).to be_empty
      end
    end

    context 'with restart_on_fail false' do
      let(:on_pass) { ->(w) { player_types('kill go2') if w[:passes] == 3 } }

      it 'returns false, as before, without a message' do
        expect(DRCT.walk_to(200, false)).to be(false)
        expect(started.size).to eq(1)
        expect(killed_messages).to be_empty
      end
    end

    # The player's ;kill lands while walk_to is itself stopping that go2 to
    # replace it (its cleanup still running, so ;kill still finds it).
    describe 'while walk_to is stopping go2 to replace it' do
      def go2(paused: false, lingers: true)
        super
      end

      # Once walk_to has stopped the first go2, the player kills it, and its
      # cleanup then finishes.
      def player_kills_dying_go2
        first = started.first
        return unless first.kills == 1 && registry.include?(first)

        player_types('kill go2')
        registry.delete(first)
      end

      context 'after the character is engaged' do
        let(:on_pass) do
          lambda do |_w|
            game_says('travel-engaged') if started.first.kills.zero?
            player_kills_dying_go2
          end
        end

        it 'neither retreats nor starts a new go2' do
          expect(DRCT.walk_to(200)).to be(false)
          expect(DRC).not_to have_received(:retreat)
          expect_walk_ended_by_kill
        end
      end

      context 'at a closed shop door it could open' do
        let(:on_pass) do
          lambda do |_w|
            game_says('travel-closed-shop') if started.first.kills.zero?
            player_kills_dying_go2
          end
        end

        it 'neither tries the door nor starts a new go2' do
          allow(DRC).to receive(:bput).with('open door', any_args).and_return('You open the door.')
          expect(DRCT.walk_to(200)).to be(false)
          expect(DRC).not_to have_received(:bput)
          expect_walk_ended_by_kill
        end
      end

      context 'after go2 stalls' do
        let(:on_pass) { ->(_w) { player_kills_dying_go2 } }

        it 'starts no new go2' do
          expect(DRCT.walk_to(200)).to be(false)
          expect_walk_ended_by_kill
        end
      end
    end
  end

  describe 'a go2 that ends without a player kill (#2657)' do
    context 'when go2 exits by itself short of the room' do
      let(:on_pass) do
        lambda do |w|
          if started.size == 1
            registry.delete(started.first) if w[:passes] == 3
          elsif registry.include?(started.last)
            arrive(started.last)
          end
        end
      end

      it 'still retries and arrives with the new go2' do
        expect(DRCT.walk_to(200)).to be(true)
        expect(started.size).to eq(2)
        expect(retry_messages).to eq(['DRCT: Failed to navigate to room 200, attempting again (1/3).'])
        expect(killed_messages).to be_empty
      end
    end

    # global_defs.rb stop_script (alias kill_script) calls Script#kill on the
    # script directly, without the mark. afk does this after clearing the
    # character's hands or feet, so that walk_to starts go2 again.
    context 'when another script stops go2 with stop_script' do
      let(:on_pass) do
        lambda do |w|
          if started.size == 1
            started.first.kill if w[:passes] == 3
          elsif registry.include?(started.last)
            arrive(started.last)
          end
        end
      end

      it 'still retries and arrives with the new go2' do
        expect(DRCT.walk_to(200)).to be(true)
        expect(started.size).to eq(2)
        expect(retry_messages.size).to eq(1)
        expect(killed_messages).to be_empty
      end
    end

    describe "walk_to's own stop and restart" do
      # The replacement go2 arrives on its first pass.
      def arrive_with_replacement
        arrive(started.last) if started.size == 2 && registry.include?(started.last)
      end

      def expect_replaced_and_arrived
        expect(started.size).to eq(2)
        expect(started.first.kills).to eq(1)
        expect(started.first.killed_externally).to be(false)
        expect(retry_messages).to be_empty
        expect(killed_messages).to be_empty
      end

      context 'when the character is engaged' do
        let(:on_pass) do
          lambda do |_w|
            started.size == 1 ? game_says('travel-engaged') : arrive_with_replacement
          end
        end

        it 'retreats, starts a new go2 and arrives' do
          expect(DRCT.walk_to(200)).to be(true)
          expect(DRC).to have_received(:retreat).once
          expect_replaced_and_arrived
        end
      end

      context 'at a closed shop door it opens' do
        let(:on_pass) do
          lambda do |_w|
            started.size == 1 ? game_says('travel-closed-shop') : arrive_with_replacement
          end
        end

        it 'starts a new go2 and arrives' do
          allow(DRC).to receive(:bput).with('open door', any_args).and_return('You open the door.')
          expect(DRCT.walk_to(200)).to be(true)
          expect_replaced_and_arrived
        end
      end

      context 'when go2 stalls' do
        let(:on_pass) { ->(_w) { arrive_with_replacement } }

        it 'starts a new go2 and arrives' do
          expect(DRCT.walk_to(200)).to be(true)
          expect_replaced_and_arrived
        end
      end
    end
  end
end
