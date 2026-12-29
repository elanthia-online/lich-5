# frozen_string_literal: true

require_relative '../../../spec_helper'

require File.join(LIB_DIR, 'dragonrealms', 'commons', 'common-travel.rb')
# The production Flags, so these examples run against the real add, delete
# and record_match rather than the spec_helper mock.
require File.join(LIB_DIR, 'dragonrealms', 'drinfomon', 'events.rb')

DRCT = Lich::DragonRealms::DRCT unless defined?(DRCT)

# Two scripts can each be inside DRCT.walk_to at once. Each walk registers
# its own recovery flags, so one walk ending, or a second walk starting,
# never takes the other walk's flags away (issue #2653).
module WalkToConcurrentSpec
  # A go2 script: never paused, and gone from the go2 list once killed.
  # A plain class, so each go2 equals only itself in the list.
  class FakeGo2
    def initialize(list, lock)
      @list = list
      @lock = lock
    end

    def paused? = false

    # Never killed from outside walk_to (see DRCT.go2_killed_externally?).
    def killed_externally = false

    def kill
      @lock.synchronize { @list.delete(self) }
    end
  end
end

RSpec.describe DRCT, '.walk_to with two walks at once' do
  let(:flags) { Lich::DragonRealms::Flags }

  # Runs the body of DRParser.check_events (drparser.rb) against the real
  # Flags, the way the game thread delivers a server line.
  def deliver(line)
    flags.matchers.each do |key, regexes|
      regexes.each do |regex|
        if (matches = line.match(regex))
          flags.record_match(key, regexes, matches)
          break
        end
      end
    end
  end

  def wait_for(seconds = 3)
    deadline = Time.now + seconds
    until yield
      raise 'timed out waiting for the walks' if Time.now > deadline

      sleep 0.005
    end
  end

  def travel_keys
    flags.matchers.keys.grep(/\Atravel-/)
  end

  # Starts a walk in its own thread, the way a second script would, and
  # returns once it is inside its wait loop: its go2 is running, its flags
  # are registered and it has checked them once.
  def start_walk(room, name)
    thread = Thread.new do
      Thread.current[:walker] = name
      DRCT.walk_to(room, false)
    end
    wait_for { thread[:parked] }
    thread
  end

  # Ends a walk's go2 the way go2 exiting does, and waits for walk_to to return.
  # Waits out a restart in progress first: after a retreat, walk_to kills the
  # old go2 and starts a new one, and only the new one is in the list.
  def end_walk(thread)
    wait_for { @go2_lock.synchronize { @go2_running.include?(thread[:go2]) } }
    @go2_lock.synchronize { @go2_running.delete(thread[:go2]) }
    expect(thread.join(3)).not_to be_nil
  end

  before(:each) do
    flags.class_variable_set(:@@flags, {})
    flags.class_variable_set(:@@matchers, {}.freeze)
    @go2_running = []
    @go2_lock = Mutex.new
    @retreats = Queue.new
    allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
    allow(DRC).to receive(:fix_standing)
    allow(XMLData).to receive(:room_description).and_return('A room')
    allow(XMLData).to receive(:room_title).and_return('[Room]')
    allow(Script).to receive(:running?).and_return(false)
    allow(Script).to receive(:running) { @go2_lock.synchronize { @go2_running.dup } }
    allow(Script).to receive(:hidden).and_return([])
    allow(DRCT).to receive(:pause) do
      Thread.current[:parked] = true
      sleep 0.005
    end
    allow(DRC).to receive(:retreat) { @retreats << Thread.current[:walker] }
    allow(DRCT).to receive(:start_go2) do |room, **_opts|
      handle = WalkToConcurrentSpec::FakeGo2.new(@go2_running, @go2_lock)
      @go2_lock.synchronize { @go2_running << handle }
      Thread.current[:go2] = handle
      Thread.current[:go2_room] = room
      handle
    end
  end

  after(:each) do
    @go2_lock.synchronize { @go2_running.clear }
  end

  { 'the second walk ends first' => %i[second first],
    'the first walk ends first'  => %i[first second] }.each do |order, (finisher, survivor)|
    context "when #{order}" do
      it 'the walk still going keeps its flags and retreats when engaged' do
        walks = { first: start_walk(200, :first) }
        walks[:second] = start_walk(300, :second)

        end_walk(walks[finisher])
        expect(travel_keys.size).to eq(2)

        deliver('You are engaged to a musk hog!')
        wait_for { @retreats.size == 1 }
        expect(@retreats.pop).to eq(survivor)

        end_walk(walks[survivor])
        expect(travel_keys).to be_empty
        expect(@retreats).to be_empty
      end
    end
  end

  it "a second walk starting keeps the first walk's engaged match it has not read yet" do
    allow(DRCT).to receive(:pause) do
      Thread.current[:parked] = true
      sleep 0.005 until Thread.current[:let_poll]
    end
    # start_walk returns once the first walk has checked its flags and is
    # waiting to check again, so the reply lands before it looks.
    first = start_walk(200, :first)
    deliver('You are engaged to a musk hog!')
    second = start_walk(300, :second)

    first[:let_poll] = true
    wait_for { @retreats.size == 1 }
    expect(@retreats.pop).to eq(:first)

    second[:let_poll] = true
    end_walk(first)
    end_walk(second)
    expect(@retreats).to be_empty
  end

  it 'a walk killed mid-walk leaves no flags behind' do
    survivor = start_walk(300, :second)
    killed = start_walk(200, :first)

    killed.kill
    expect(killed.join(3)).not_to be_nil
    expect(travel_keys.size).to eq(2)

    end_walk(survivor)
    expect(travel_keys).to be_empty
  end

  it 'both walks recover from one engaged reply while both are going' do
    first = start_walk(200, :first)
    second = start_walk(300, :second)

    deliver('You are engaged to a musk hog!')
    wait_for { @retreats.size == 2 }

    end_walk(first)
    end_walk(second)
    expect([@retreats.pop, @retreats.pop]).to contain_exactly(:first, :second)
    expect(travel_keys).to be_empty
  end
end
