# frozen_string_literal: true

require_relative '../../spec_helper'
require 'gemstone/infomon/status'
require 'gemstone/stance'
require 'timeout'
require_relative '../../../lib/common/wait_response'
require_relative '../../support/global_defs_spec_source'

# Stance reads through Char, which spec_helper only gives a name. Add the two
# readers it needs, backed by plain accessors so examples can set them.
module Char
  class << self
    attr_accessor :stance, :percent_stance
  end
end

module Kernel
  def dothistimeout(_action, _timeout, _success_line, interrupt: nil); end unless method_defined?(:dothistimeout)
end

RSpec.describe Lich::Gemstone::Stance do
  before do
    Char.stance = 'offensive'
    Char.percent_stance = 0
    allow(described_class).to receive(:checkcastrt).and_return(0)
    allow(described_class).to receive(:waitrt?)
    allow(described_class).to receive(:fput)
    allow(described_class).to receive(:dothistimeout)
    allow(described_class).to receive(:perfection?).and_return(false)
    allow(Lich::Gemstone::Status).to receive(:dead?).and_return(false)
  end

  describe '.normalize' do
    it 'accepts full names' do
      expect(described_class.normalize('defensive')).to eq(['defensive', nil])
    end

    it 'accepts three-letter prefixes, any case' do
      expect(described_class.normalize('DEF')).to eq(['defensive', nil])
      expect(described_class.normalize('adv')).to eq(['advance', nil])
      expect(described_class.normalize('gua')).to eq(['guarded', nil])
    end

    it 'accepts symbols' do
      expect(described_class.normalize(:off)).to eq(['offensive', nil])
    end

    it 'maps a percent to its band and keeps the percent' do
      expect(described_class.normalize(0)).to eq(['offensive', 0])
      expect(described_class.normalize(20)).to eq(['advance', 20])
      expect(described_class.normalize(40)).to eq(['forward', 40])
      expect(described_class.normalize(60)).to eq(['neutral', 60])
      expect(described_class.normalize(80)).to eq(['guarded', 80])
      expect(described_class.normalize(90)).to eq(['defensive', 90])
      expect(described_class.normalize('100')).to eq(['defensive', 100])
    end

    it 'rejects percents that are not multiples of ten in range' do
      expect { described_class.normalize(55) }.to raise_error(ArgumentError)
      expect { described_class.normalize(110) }.to raise_error(ArgumentError)
    end

    it 'rejects unknown names and types' do
      expect { described_class.normalize('sideways') }.to raise_error(ArgumentError)
      expect { described_class.normalize('') }.to raise_error(ArgumentError)
      expect { described_class.normalize(nil) }.to raise_error(ArgumentError)
    end

    it 'rejects words that merely share the first three letters of a stance name' do
      expect { described_class.normalize('guardian') }.to raise_error(ArgumentError)
      expect { described_class.normalize('advertised') }.to raise_error(ArgumentError)
      expect { described_class.normalize('foreclosure') }.to raise_error(ArgumentError)
      expect { described_class.normalize('definitely') }.to raise_error(ArgumentError)
      expect { described_class.normalize('neuralgic') }.to raise_error(ArgumentError)
      expect { described_class.normalize('offer') }.to raise_error(ArgumentError)
    end

    it 'accepts prefixes of every length, not just three characters' do
      expect(described_class.normalize('defe')).to eq(['defensive', nil])
      expect(described_class.normalize('defens')).to eq(['defensive', nil])
      expect(described_class.normalize('guard')).to eq(['guarded', nil])
    end
  end

  describe 'CONFIRM and REFUSED' do
    it 'matches every refusal line in both constants' do
      described_class::DECLINED.each do |pattern|
        line = case pattern.source
               when /rage/ then 'Your rage causes you to use all of your skill in an all out attack!  You are unable to change your stance.'
               when /unable/ then 'You are unable to change your stance.'
               else 'Cast Roundtime in effect for 3 seconds.'
               end
        expect(line).to match(described_class::CONFIRM)
        expect(line).to match(described_class::REFUSED)
      end
    end

    it 'matches acceptance lines in CONFIRM but not REFUSED' do
      ['You are now in a defensive stance.',
       'You move into an offensive stance.',
       'You fall back into a guarded stance.',
       'You are now using 40% of your combat skill to defend yourself.'].each do |line|
        expect(line).to match(described_class::CONFIRM)
        expect(line).not_to match(described_class::REFUSED)
      end
    end

    # psms/cman.rb prints this line for CMAN STANCE INFO; it must not pass
    # for the reply to CMAN STANCE N.
    it "does not mistake Stance Perfection's info line for a confirmation" do
      expect('You are currently using 40% of your combat skill to defend yourself.').not_to match(described_class::CONFIRM)
    end

    it 'does not take a custom weapon stance message as a known line' do
      expect("Stepping out, you lunge as you thrust and rotate the head of your ko'nag-hafted shield-breaker.")
        .not_to match(described_class::CONFIRM)
    end
  end

  describe '.at?' do
    it 'compares names' do
      Char.stance = 'guarded'
      expect(described_class.at?('gua')).to be true
      expect(described_class.at?('defensive')).to be false
    end

    it 'compares exact percent for numeric targets' do
      Char.stance = 'guarded'
      Char.percent_stance = 70
      expect(described_class.at?(70)).to be true
      expect(described_class.at?(80)).to be false
    end
  end

  describe '.safest' do
    it 'is defensive with no cast roundtime' do
      expect(described_class.safest).to eq('defensive')
    end

    it 'is guarded during cast roundtime' do
      allow(described_class).to receive(:checkcastrt).and_return(2)
      expect(described_class.safest).to eq('guarded')
    end
  end

  describe '.change' do
    it 'does nothing when already in the stance' do
      Char.stance = 'defensive'
      expect(described_class).not_to receive(:dothistimeout)
      expect(described_class.change('defensive')).to be true
    end

    it 'sends anyway when forced' do
      Char.stance = 'defensive'
      expect(described_class).to receive(:dothistimeout)
        .with('stance defensive', described_class::DEFAULT_TIMEOUT, described_class::CONFIRM, interrupt: nil)
        .and_return('You are now in a defensive stance.')
      expect(described_class.change('defensive', force: true)).to be true
    end

    it 'waits out roundtime, sends, and waits on the bar or a refusal' do
      expect(described_class).to receive(:waitrt?).ordered
      expect(described_class).to receive(:dothistimeout)
        .with('stance guarded', 3, described_class::REFUSED, interrupt: kind_of(Proc)).ordered do
          Char.stance = 'guarded'
          Char.percent_stance = 80
          nil
        end
      expect(described_class.change(:guarded)).to be true
    end

    it 'accepts the fall-back phrasing' do
      allow(described_class).to receive(:dothistimeout).and_return('You fall back into a guarded stance.')
      expect(described_class.change('guarded')).to be true
    end

    it 'returns false when the game refuses' do
      allow(described_class).to receive(:dothistimeout).and_return('You are unable to change your stance.')
      expect(described_class.change('guarded')).to be false
    end

    it 'returns false on cast roundtime refusal' do
      allow(described_class).to receive(:dothistimeout).and_return('Cast Roundtime in effect.')
      expect(described_class.change('defensive')).to be false
    end

    it 'returns false when nothing confirms and the stance has not changed' do
      allow(described_class).to receive(:dothistimeout).and_return(nil)
      expect(described_class.change('defensive')).to be false
    end

    it 'returns true when the wait ends with no known line but the stance bar shows the target' do
      allow(described_class).to receive(:dothistimeout) do
        Char.stance = 'defensive'
        Char.percent_stance = 100
        nil
      end
      expect(described_class.change('defensive')).to be true
    end

    it 'ends the wait on stance state when not already in the stance' do
      expect(described_class).to receive(:dothistimeout) do |*, interrupt:|
        expect(interrupt.call).to be false
        Char.stance = 'defensive'
        expect(interrupt.call).to be true
        nil
      end
      described_class.change('defensive')
    end

    it 'returns false without sending when dead' do
      allow(Lich::Gemstone::Status).to receive(:dead?).and_return(true)
      expect(described_class).not_to receive(:dothistimeout)
      expect(described_class.change('defensive')).to be false
    end

    it 'fires through fput and does not wait when wait is false' do
      expect(described_class).to receive(:fput).with('stance neutral')
      expect(described_class).not_to receive(:dothistimeout)
      expect(described_class.change('neutral', wait: false)).to be true
    end

    it 'honours a custom timeout' do
      expect(described_class).to receive(:dothistimeout).with('stance forward', 7, anything, anything).and_return('You move into a forward stance.')
      described_class.change('forward', timeout: 7)
    end

    context 'with a percent target' do
      it 'uses cman stance when Stance Perfection is known' do
        allow(described_class).to receive(:perfection?).and_return(true)
        expect(described_class).to receive(:dothistimeout).with('cman stance 80', anything, anything, anything).and_return('You move into a guarded stance.')
        expect(described_class.change(80)).to be true
      end

      it 'falls back to the band name without Stance Perfection' do
        expect(described_class).to receive(:dothistimeout).with('stance guarded', anything, anything, anything).and_return('You move into a guarded stance.')
        expect(described_class.change(80)).to be true
      end

      it 'is a no-op when already at that exact percent' do
        Char.stance = 'guarded'
        Char.percent_stance = 80
        expect(described_class).not_to receive(:dothistimeout)
        expect(described_class.change(80)).to be true
      end

      it 'without Stance Perfection, is a no-op when already in the band (stance guarded lands on 80, not 70)' do
        Char.stance = 'guarded'
        Char.percent_stance = 80
        expect(described_class).not_to receive(:dothistimeout)
        expect(described_class.change(70)).to be true
      end

      it 'with Stance Perfection, still sends when in the band but not at the percent' do
        Char.stance = 'guarded'
        Char.percent_stance = 80
        allow(described_class).to receive(:perfection?).and_return(true)
        expect(described_class).to receive(:dothistimeout).with('cman stance 70', anything, anything, anything)
                                                          .and_return('You are now using 70% of your combat skill to defend yourself.')
        expect(described_class.change(70)).to be true
      end

      it 'still sends when in the band but not at the percent' do
        Char.stance = 'guarded'
        Char.percent_stance = 70
        allow(described_class).to receive(:perfection?).and_return(true)
        expect(described_class).to receive(:dothistimeout).with('cman stance 80', anything, anything, anything).and_return('You move into a guarded stance.')
        described_class.change(80)
      end
    end

    it 'raises on an unknown stance before touching the game' do
      expect(described_class).not_to receive(:dothistimeout)
      expect { described_class.change('sideways') }.to raise_error(ArgumentError)
    end
  end

  describe 'CONFIRM' do
    it 'matches every line the game answers with' do
      [
        'You are now in an offensive stance.',
        'You move into a guarded stance.',
        'You fall back into a defensive stance.',
        'You are unable to change your stance.',
        'Cast Roundtime in effect.  Stance change not allowed.',
      ].each do |line|
        expect(line).to match(described_class::CONFIRM)
      end
    end
  end
end

# Stance.change against the dothistimeout that ships in lib/global_defs.rb,
# with a stand-in game that answers each command the way the server does:
# the stance bar update (pbarStance) first, then the reply text. The server
# sends the bar twice: the combat-dialog copy on a line of its own, then the
# stance-dialog copy ahead of the text on the next line. Lich parses a line's
# XML into XMLData before it hands the text to scripts (games.rb), so the
# stand-in moves Char.stance / Char.percent_stance before the text becomes
# readable. The reply lands on the first read after the send, unless it is
# marked split, in which case the text is still in flight when the bar ends
# the wait and only arrives after the next command's buffer clear.
#
# Reply lines are verbatim: the shield-breaker messages and the cman stance
# reply are the reporter's raw XML captures on issue #2778; the guarded line
# and "A clean miss." are from spec/fixtures/replay/thrust.txt; the rage line
# is quoted in gs-scripts webdispel.lic.
RSpec.describe Lich::Gemstone::Stance, '.change against the real dothistimeout' do
  # The stand-in game. dothistimeout runs as one of its methods, so put,
  # get?, wait_while and stunned? resolve here.
  game_class = Class.new do
    GlobalDefsSpecSource.define(self, 'dothistimeout')

    attr_reader :sent, :reads, :read_lines

    def initialize(replies)
      @replies = replies
      @sent = []
      @buffer = []
      @pending = nil
      @reads = 0
      @read_lines = []
    end

    def put(command)
      @sent << command
      # Text from the previous reply that was still on its way: it reaches
      # the buffer after dothistimeout's clear, ahead of this command's reply.
      @buffer << @late if @late
      @late = nil
      @pending = @replies.fetch(command) { raise "unscripted command #{command.inspect}" }
    end

    # Bounded so a wait that never ends fails instead of hanging the suite.
    def get?
      @reads += 1
      raise 'dothistimeout still reading after 200 polls' if @reads > 200

      if @pending
        reply = @pending
        @pending = nil
        Char.stance = reply[:stance] if reply.key?(:stance)
        Char.percent_stance = reply[:percent] if reply.key?(:percent)
        # split: the combat-dialog bar line arrives on its own and the text
        # line has not been read yet when the bar ends the wait.
        if reply[:split]
          @late = reply[:line]
        elsif reply[:line]
          @buffer << reply[:line]
        end
      end
      line = @buffer.shift
      @read_lines << line if line
      line
    end

    def clear_buffer
      @buffer.clear
    end

    def wait_while; end

    def stunned?
      false
    end
  end

  let(:replies) { {} }
  let(:game) { game_class.new(replies) }

  before do
    Char.stance = 'offensive'
    Char.percent_stance = 0
    # Script.current.clear empties the script's downstream buffer.
    script = double('script')
    allow(script).to receive(:clear) { game.clear_buffer }
    allow(Script).to receive(:current).and_return(script)
    allow(Script).to receive(:execution_sleep) { |seconds| sleep(seconds) }
    allow(described_class).to receive(:waitrt?)
    allow(described_class).to receive(:perfection?).and_return(false)
    allow(Lich::Gemstone::Status).to receive(:dead?).and_return(false)
    allow(described_class).to receive(:dothistimeout) { |*args, **kwargs| game.dothistimeout(*args, **kwargs) }
  end

  def timed
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = Timeout.timeout(5) { yield }
    [result, Process.clock_gettime(Process::CLOCK_MONOTONIC) - started]
  end

  context 'with a weapon that has its own stance messages' do
    let(:replies) do
      {
        'stance offensive' => { stance: 'offensive', percent: 0,
                                line: "Stepping out, you lunge as you thrust and rotate the head of your ko'nag-hafted shield-breaker." },
        'stance neutral'   => { stance: 'neutral', percent: 60,
                                line: "Resting the butt of your ko'nag-hafted shield-breaker on the ground, you glance about looking for signs of danger." },
        'stance defensive' => { stance: 'defensive', percent: 100,
                                line: "Pulling your ko'nag-hafted shield-breaker across your body, you position yourself in a defensive stance." },
      }
    end

    it 'confirms each change from the stance bar without waiting out the timeout' do
      Char.stance = 'defensive'
      Char.percent_stance = 100
      %w[offensive neutral defensive].each do |name|
        result, elapsed = timed { described_class.change(name) }
        expect(result).to be(true), "stance #{name} returned #{result.inspect}"
        expect(elapsed).to be < 0.5
        expect(described_class.at?(name)).to be true
      end
      expect(game.sent).to eq(['stance offensive', 'stance neutral', 'stance defensive'])
    end
  end

  context 'with Stance Perfection' do
    before { allow(described_class).to receive(:perfection?).and_return(true) }

    let(:replies) do
      { 'cman stance 40' => { stance: 'forward', percent: 40,
                              line: 'You are now using 40% of your combat skill to defend yourself.' } }
    end

    it 'confirms cman stance 40 from defensive at once' do
      Char.stance = 'defensive'
      Char.percent_stance = 100
      result, elapsed = timed { described_class.change(40) }
      expect(result).to be true
      expect(elapsed).to be < 0.5
      expect(game.sent).to eq(['cman stance 40'])
    end

    context 'when forced while already at 40% (the game sends no stance bar update)' do
      let(:replies) do
        { 'cman stance 40' => { line: 'You are now using 40% of your combat skill to defend yourself.' } }
      end

      before do
        Char.stance = 'forward'
        Char.percent_stance = 40
      end

      it 'ends the wait on the reply text' do
        result, elapsed = timed { described_class.change(40, force: true) }
        expect(result).to be true
        expect(elapsed).to be < 0.5
        expect(game.read_lines).to eq(['You are now using 40% of your combat skill to defend yourself.'])
      end

      it 'without the cman reply pattern, waits out the timeout and still reports the real state' do
        stub_const("#{described_class}::CONFIRM", Regexp.union(*described_class::ACCEPTED.first(2), *described_class::DECLINED))
        result, elapsed = timed { described_class.change(40, force: true, timeout: 0.3) }
        expect(result).to be true
        expect(elapsed).to be >= 0.3
      end
    end
  end

  context 'with a percent target and no Stance Perfection' do
    let(:replies) do
      { 'stance guarded' => { stance: 'guarded', percent: 80, line: 'You are now in a guarded stance.' } }
    end

    it 'sends stance guarded once, then treats the band as reached' do
      expect(described_class.change(70)).to be true
      expect(described_class.change(70)).to be true
      expect(game.sent).to eq(['stance guarded'])
      expect(Char.percent_stance).to eq(80)
    end
  end

  context 'when the game refuses' do
    it 'returns false on a known refusal without waiting' do
      replies['stance defensive'] = { line: 'You are unable to change your stance.' }
      result, elapsed = timed { described_class.change('defensive') }
      expect(result).to be false
      expect(elapsed).to be < 0.5
    end

    it 'returns false on the rage refusal without waiting' do
      replies['stance defensive'] = {
        line: 'Your rage causes you to use all of your skill in an all out attack!  You are unable to change your stance.',
      }
      result, elapsed = timed { described_class.change('defensive') }
      expect(result).to be false
      expect(elapsed).to be < 0.5
    end

    it 'waits out the timeout and returns false when no known line arrives and the stance bar never moves' do
      replies['stance defensive'] = { line: 'A clean miss.' }
      result, elapsed = timed { described_class.change('defensive', timeout: 0.3) }
      expect(result).to be false
      expect(elapsed).to be >= 0.3
      expect(described_class.at?('offensive')).to be true
    end
  end

  context 'when the bar ends one change before its reply text has been read' do
    let(:replies) do
      {
        'stance guarded'   => { stance: 'guarded', percent: 80, split: true,
                                line: 'You are now in a guarded stance.' },
        'stance defensive' => { line: 'You are unable to change your stance.' },
      }
    end

    it 'does not let the late text confirm the next change' do
      expect(described_class.change('guarded')).to be true
      result, elapsed = timed { described_class.change('defensive') }
      expect(result).to be false
      expect(elapsed).to be < 0.5
      expect(described_class.at?('guarded')).to be true
      expect(game.read_lines).to eq(['You are now in a guarded stance.', 'You are unable to change your stance.'])
    end

    it 'without a refusal, waits for the bar and reports the real state' do
      replies['stance defensive'] = { line: 'A clean miss.' }
      expect(described_class.change('guarded')).to be true
      result, elapsed = timed { described_class.change('defensive', timeout: 0.3) }
      expect(result).to be false
      expect(elapsed).to be >= 0.3
    end
  end

  context 'when forced while already in the stance' do
    let(:replies) do
      { 'stance guarded' => { line: 'You are now in a guarded stance.' } }
    end

    it 'waits for the reply text instead of returning on the unchanged bar' do
      Char.stance = 'guarded'
      Char.percent_stance = 80
      result, = timed { described_class.change('guarded', force: true) }
      expect(result).to be true
      expect(game.sent).to eq(['stance guarded'])
      expect(game.read_lines).to eq(['You are now in a guarded stance.'])
    end
  end
end
