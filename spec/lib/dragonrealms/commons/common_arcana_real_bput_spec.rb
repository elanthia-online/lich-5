# frozen_string_literal: true

require_relative '../../../spec_helper'
require_relative '../../../../lib/dragonrealms/commons/common'
require_relative '../../../../lib/dragonrealms/commons/common-arcana'

# DRCA.prepare? and DRCA.cast? run through the real DRC.bput here, against a
# small model of the game stream: each send queues that send's replies and
# get? reads them back in order. A queued line has arrived, so it also sets any
# Flag whose registered pattern it matches, as DRParser.check_events does in
# the game thread whether or not the script ever reads the line.
# common_arcana_spec.rb stubs DRC.bput, so this file pins what only the real
# bput decides: bput returns the leftmost match of the first message pattern
# that matches a line, so a custom message pattern that makes an empty match on
# a line makes bput return '' for that line. The examples use lookaheads for
# text on the line, such as '(?=A goblin)', which make an empty match only on
# lines containing that text, so DRCA.custom_message_pattern can't tell them
# from a real message and passes them through. bput tries the built-in
# messages before the custom ones, and handles its own retry replies (a wait,
# a stun...) before matching anything.
RSpec.describe 'DRCA spell helpers through the real DRC.bput' do
  let(:drc) { Lich::DragonRealms::DRC }
  let(:drca) { Lich::DragonRealms::DRCA }
  let(:buffer) { [] }
  let(:sent) { [] }
  let(:spell_data) do
    OpenStruct.new(
      prep_messages: ['You begin to', 'Something in the area interferes with your spell preparations'],
      cast_messages: ['You gesture', 'Your target pattern dissipates'],
      invoke_messages: ['Your cambrinth absorbs', 'Invoke what?']
    )
  end

  before do
    Flags.reset!
    drca.instance_variable_set(:@backfired_status, false)
    allow(drca).to receive(:get_data).and_return(spell_data)
    allow(drca).to receive(:waitrt?)
    allow(drca).to receive(:pause)
    allow(drc).to receive(:waitrt?)
    allow(drc).to receive(:clear) { buffer.clear }
    allow(drc).to receive(:pause) { |_seconds| sleep(0.001) }
  end

  def game(replies)
    allow(drc).to receive(:put) do |message|
      sent << message
      arrive(*Array(replies[message]))
    end
    allow(drc).to receive(:get?) { buffer.shift }
  end

  # A line arriving from the game: queue it for get?, and set the Flags and
  # the DRSymbiosis state it matches, at arrival rather than when the script
  # reads it, as DRParser does.
  def arrive(*lines)
    lines.each do |line|
      Lich::DragonRealms::DRSymbiosis.observe(line)
      Flags.matchers.each do |name, patterns|
        match = patterns.lazy.map { |pattern| line.match(pattern) }.find(&:itself)
        Flags[name] = match if match
      end
      buffer << line
    end
  end

  describe '.prepare?' do
    it "returns the listed prep message when a custom message cannot match ''" do
      game('prepare fireball 10' => ['A goblin arrives.', 'You begin to chant.'])
      expect(drca.prepare?('fireball', 10, false, 'prepare', false, nil, false, 'You chant')).to eq('You begin to')
      expect(buffer).to be_empty
    end

    it "returns '' on the first unrelated line when the custom prep message makes an empty match on it" do
      game('prepare fireball 10' => ['A goblin arrives.', 'You begin to chant.'])
      expect(drca.prepare?('fireball', 10, false, 'prepare', false, nil, false, 'You chant|(?=A goblin)')).to eq('')
      expect(buffer).to eq(['You begin to chant.'])
    end

    it "returns '' the same way for a custom_spell_prep fallback that makes an empty match on the line" do
      game('prepare fireball 10' => ['A goblin arrives.', 'You begin to chant.'])
      expect(drca.prepare?('fireball', 10, custom_spell_prep: '(?=A goblin)|You chant')).to eq('')
      expect(buffer).to eq(['You begin to chant.'])
    end

    it 'still returns false when the first line is a failure the built-in list matches' do
      game('prepare fireball 10' => ['Something in the area interferes with your spell preparations'])
      expect(drca.prepare?('fireball', 10, false, 'prepare', false, nil, false, 'You chant|(?=Something)')).to be false
    end

    it "returns the custom text, not '', when the first line starts with it" do
      game('prepare fireball 10' => ['You chant softly.', 'You begin to chant.'])
      expect(drca.prepare?('fireball', 10, false, 'prepare', false, nil, false, 'You chant|(?=A goblin)')).to eq('You chant')
      expect(buffer).to eq(['You begin to chant.'])
    end

    it "returns '' even on a line that starts with the custom text when the pattern's empty-matching branch comes first" do
      game('prepare fireball 10' => ['You chant softly.', 'You begin to chant.'])
      expect(drca.prepare?('fireball', 10, false, 'prepare', false, nil, false, '(?=You chant)|You chant')).to eq('')
      expect(buffer).to eq(['You begin to chant.'])
    end

    it "returns '' when a per-spell message that makes an empty match on the line comes before a custom_spell_prep the line starts with" do
      game('prepare fireball 10' => ['You murmur the words.', 'You begin to chant.'])
      expect(drca.prepare?('fireball', 10, false, 'prepare', false, nil, false, '(?=You murmur)', custom_spell_prep: 'You murmur')).to eq('')
      expect(buffer).to eq(['You begin to chant.'])
    end

    it "returns the whole line, not '', for a custom pattern that consumes the whole line, such as '.+'" do
      game('prepare fireball 10' => ['A goblin arrives.', 'You begin to chant.'])
      expect(drca.prepare?('fireball', 10, false, 'prepare', false, nil, false, '.+')).to eq('A goblin arrives.')
      expect(buffer).to eq(['You begin to chant.'])
    end

    it "resends on a wait reply rather than returning '' for it" do
      replies = [['...wait 1 seconds.'], ['You begin to chant.']]
      allow(drc).to receive(:put) do |message|
        sent << message
        arrive(*(replies.shift || []))
      end
      allow(drc).to receive(:get?) { buffer.shift }
      expect(drca.prepare?('fireball', 10, false, 'prepare', false, nil, false, 'You chant|(?=\.\.\.wait)')).to eq('You begin to')
      expect(sent).to eq(['prepare fireball 10', 'prepare fireball 10'])
    end

    it "resends on a type-ahead reply rather than returning '' for it" do
      replies = [['Sorry, you may only type ahead 1 command.'], ['You begin to chant.']]
      allow(drc).to receive(:put) do |message|
        sent << message
        arrive(*(replies.shift || []))
      end
      allow(drc).to receive(:get?) { buffer.shift }
      expect(drca.prepare?('fireball', 10, custom_spell_prep: '(?=Sorry)|You chant')).to eq('You begin to')
      expect(sent).to eq(['prepare fireball 10', 'prepare fireball 10'])
    end

    it "reads past the can't-move line when no message matches it" do
      game('prepare fireball 10' => ["You don't seem to be able to move to do that.", 'You begin to chant.'])
      expect(drca.prepare?('fireball', 10, custom_spell_prep: 'You chant')).to eq('You begin to')
      expect(sent).to eq(['prepare fireball 10'])
    end

    it "returns '' for the can't-move line, as for any other line, when the custom prep message makes an empty match on it" do
      game('prepare fireball 10' => ["You don't seem to be able to move to do that.", 'You begin to chant.'])
      expect(drca.prepare?('fireball', 10, custom_spell_prep: "(?=You don't)|You chant")).to eq('')
      expect(buffer).to eq(['You begin to chant.'])
      expect(sent).to eq(['prepare fireball 10'])
    end
  end

  describe '.cast?' do
    it 'returns false when a failure line follows an unrelated line and no custom message makes an empty match' do
      game(
        'cast'         => ['A goblin arrives.', 'Something is interfering with the spell', 'You gesture.'],
        'release mana' => ["You aren't harnessing any mana"]
      )
      expect(drca.cast?('cast', false, [], [], 'You gesture')).to be false
      expect(sent).to eq(['cast', 'release mana'])
    end

    it "still returns false with a custom cast message that makes an empty match on the unrelated line when the failure line has arrived behind the unrelated line" do
      game(
        'cast'         => ['A goblin arrives.', 'Something is interfering with the spell', 'You gesture.'],
        'release mana' => ["You aren't harnessing any mana"]
      )
      expect(drca.cast?('cast', false, [], [], 'You gesture|(?=A goblin)')).to be false
      expect(sent).to eq(['cast', 'release mana'])
    end

    it "returns true on the first unrelated line when the custom cast message makes an empty match on it, missing a failure line that arrives after the flag read" do
      game('cast' => ['A goblin arrives.'])
      expect(drca.cast?('cast', false, [], [], 'You gesture|(?=A goblin)')).to be true
      expect(sent).to eq(['cast'])
      arrive('Something is interfering with the spell')
      expect(Flags['spell-fail']).to be_truthy
    end

    it 'fails the next cast when a missed failure line arrives while that cast is running' do
      replies = [['A goblin arrives.'], ['Something is interfering with the spell', 'You gesture.']]
      allow(drc).to receive(:put) do |message|
        sent << message
        arrive(*(message == 'cast' ? replies.shift : ["You aren't harnessing any mana"]))
      end
      allow(drc).to receive(:get?) { buffer.shift }
      expect(drca.cast?('cast', false, [], [], 'You gesture|(?=A goblin)')).to be true
      expect(drca.cast?('cast', false, [], [], 'You gesture|(?=A goblin)')).to be false
      expect(sent).to eq(['cast', 'cast', 'release mana'])
    end
  end

  # A cast at a target pattern whose creature has just died. The game keeps
  # the spell prepared: a release right after this line lets the spell's
  # energies dissipate ("You let your concentration lapse and feel the
  # spell's energies dissipate."). Verbatim from DR logs, December 2026.
  describe '.cast? at a pattern whose creature died' do
    let(:target_dead) { 'Your target pattern dissipates because the jeol moradu is dead, but the main spell remains intact.' }

    # Unchanged: the reply's own release, then the spell-fail release of mana.
    it 'releases the spell and mana by default, as before' do
      game(
        'cast'          => [target_dead],
        'release spell' => ["You let your concentration lapse and feel the spell's energies dissipate."],
        'release mana'  => ["You aren't harnessing any mana."]
      )
      expect(drca.cast?).to be false
      expect(sent).to eq(['cast', 'release spell', 'release mana', 'release mana'])
    end

    it 'keeps the prepared spell, its mana and its symbiosis with keep_on_target_dead' do
      game('cast' => [target_dead])
      expect(drca.cast?('cast', true, keep_on_target_dead: true)).to be false
      expect(sent).to eq(['cast'])
    end

    it 'still releases on any other failure with keep_on_target_dead' do
      game(
        'cast'         => ['Something is interfering with the spell', 'You gesture.'],
        'release mana' => ["You aren't harnessing any mana."]
      )
      expect(drca.cast?(keep_on_target_dead: true)).to be false
      expect(sent).to eq(['cast', 'release mana'])
    end

    it 'keeps the spell when the barrage fallback cast meets the dead creature' do
      game(
        'barrage goblin' => ['That was an invalid attack choice.'],
        'cast'           => [target_dead]
      )
      expect(drca.cast?('barrage goblin', keep_on_target_dead: true)).to be false
      expect(sent).to eq(['barrage goblin', 'cast'])
    end
  end

  # A sorcerous backlash arrives on the line after "You gesture.", which ends
  # the cast bput, and the spell fails at every tier. The game names the mana
  # of the caster's guild, so only the Necromancer's "unfocused" wording used
  # to set spell-fail; every other guild's backlash read as a cast that went
  # off. Lines are verbatim from DR logs, December 2026 (Tenuk 12-20 and 12-25
  # NZ; Lilwea, Nelis, Fidon, Cithrin).
  describe '.cast? after a sorcerous backlash' do
    backlash_lines = [
      'The spell pattern resists the influx of Holy mana and fails completely.',
      'The spell pattern resists the influx of Holy mana though you are able to channel the worst of the backlash into your nervous system.',
      'The spell pattern resists the influx of Elemental mana and fails completely.',
      'The spell pattern resists the influx of Life mana though the backlash leaves you stunned!',
      'The spell pattern resists the influx of Lunar mana, and a strange burning sensation backwashes from the spell pattern into your body.',
      'The spell pattern resists the influx of unfocused mana and fails completely.'
    ]

    backlash_lines.each do |backlash|
      it "returns false and releases mana for: #{backlash}" do
        game('cast' => ['You gesture.', backlash], 'release mana' => ["You aren't harnessing any mana."])
        expect(drca.cast?).to be false
        expect(sent).to eq(['cast', 'release mana'])
      end
    end

    it 'releases the symbiosis as well when the backlashed cast used one' do
      game(
        'cast'              => ['You gesture.', backlash_lines.first],
        'release mana'      => ["You aren't harnessing any mana."],
        'release symbiosis' => ['You release the Chaos symbiosis.']
      )
      expect(drca.cast?('cast', true)).to be false
      expect(sent).to eq(['cast', 'release mana', 'release symbiosis'])
    end

    # A type-ahead refusal for another script's command lands just before the
    # forget prompt, with the state unknown (soon after login). bput used to
    # resend on it, and the resend confirmed the prompt.
    it 'sends release symbiosis once when a type-ahead refusal meant for another command arrives first' do
      replies = [['Sorry, you may only type ahead 1 command.',
                  "Are you sure you'd like to remove the Chaos symbiosis from your memory?  Repeat this command in 30 seconds to confirm."],
                 ['You intentionally wipe the Chaos symbiosis from your memory.']]
      allow(drc).to receive(:put) do |message|
        sent << message
        arrive(*(message == 'release symbiosis' ? replies.shift : []))
      end
      allow(drc).to receive(:get?) { buffer.shift }
      expect(drca.release_symbiosis).to eq(:confirm_prompt)
      expect(sent).to eq(['release symbiosis'])
    end

    it 'still returns true when the symbiosis took and no backlash line arrived' do
      game('cast' => ['You gesture.', 'Familiar streams of magic blend with the weave of your Protection from Evil spell and you feel your discipline increase.'])
      expect(drca.cast?('cast', true)).to be true
      expect(sent).to eq(['cast'])
    end

    it 'leaves backfired? to the backfire line: a backlash is not a backfire' do
      game('cast' => ['You gesture.', backlash_lines.first], 'release mana' => ["You aren't harnessing any mana."])
      drca.cast?
      expect(drca.backfired?).to be_falsey
    end
  end

  # prep_confirmed? (used by ritual and cast_spell) reads the prepared-spell
  # indicator, which the game sets on the same line as its prep reply. Here a
  # prep reply can be held back until the script pauses, as a reply that lands
  # just after bput returned would be, and it sets the indicator when it
  # arrives. bput's own timeout runs on a virtual clock, so a prep that bput
  # times out on costs no real time.
  describe '.ritual after a prep that bput matched nothing for' do
    let(:settings) { OpenStruct.new(ignored_npcs: [], custom_spell_prep: nil) }
    let(:data) do
      { 'abbrev' => 'fireball', 'mana' => 10, 'skip_retreat' => true, 'focus' => 'totem', 'cast' => 'cast',
        'before' => [], 'after' => [] }
    end
    let(:held_back) { [] }
    let(:not_casting) { "DRCA: no prep reply was recognised for 'fireball' and no spell is being prepared - not casting" }

    before do
      Lich::Messaging.clear_messages!
      @indicator = 'None'
      @clock = 0.0
      base = Time.at(1_700_000_000)
      allow(Time).to receive(:now) { base + @clock }
      allow(drc).to receive(:pause) { |seconds = 1| @clock += seconds.to_f }
      allow(XMLData).to receive(:prepared_spell) { @indicator }
      allow(drca).to receive(:checkprep).and_return('None')
      allow(drc).to receive(:release_invisibility)
      allow(drca).to receive(:find_focus)
      allow(drca).to receive(:invoke)
      allow(drca).to receive(:stow_focus)
      allow(drca).to receive(:waitcastrt?)
      allow(drca).to receive(:pause) do |seconds|
        @clock += seconds.to_f
        line = held_back.shift
        next unless line

        @indicator = 'Fire Ball'
        arrive(line)
      end
    end

    # The empty-matching custom message makes bput return '' at once, on the
    # unrelated first line; without one, bput returns '' when it times out.
    [['an empty-matching custom prep message', { 'custom_prep_message' => 'You chant|' }],
     ['a bput timeout', {}]].each do |label, extra|
      context "after #{label}" do
        it 'goes on to the focus and the cast when the prep reply lands during the wait' do
          game('prepare fireball 10' => ['A goblin arrives.'], 'cast' => ['You gesture.'])
          held_back << 'You begin to chant.'
          drca.ritual(data.merge(extra), settings)
          expect(drca).to have_received(:invoke).with('totem', nil, nil)
          expect(sent).to eq(['prepare fireball 10', 'cast'])
        end

        it 'stops without touching the focus or casting, and releases the prep, when no prep reply lands' do
          game('prepare fireball 10' => ['A goblin arrives.'], 'release spell' => ["You aren't preparing a spell."])
          expect(drca.ritual(data.merge(extra), settings)).to be_nil
          expect(drca).not_to have_received(:find_focus)
          expect(sent).to eq(['prepare fireball 10', 'release spell'])
          # At most bput's 15 s timeout, then prep_confirmed?'s whole wait.
          expect(@clock).to be_between(DRCA::PREP_CONFIRM_WAIT_SECONDS - 0.01, 15 + DRCA::PREP_CONFIRM_WAIT_SECONDS + 0.5)
          expect(Lich::Messaging.messages.map { |m| m[:message] }).to include(not_casting)
        end
      end
    end
  end

  # The game handles commands in order. During a server stall nothing is
  # answered until it ends, then every queued command is answered in turn.
  # Two cast_spell? calls run back to back on a virtual clock, the first one
  # sent while the server is stalled for longer than bput's timeouts plus
  # prep_confirmed?'s wait.
  describe '.cast_spell? across a server stall' do
    let(:settings) { OpenStruct.new(custom_spell_prep: nil, runestone_storage: 'bag', use_harness_when_arcana_locked: false) }
    let(:spell_data) do
      OpenStruct.new(
        prep_messages: ['You begin to', 'You are already preparing', 'Something in the area interferes with your spell preparations'],
        cast_messages: ['You gesture', "You don't have a spell prepared"],
        invoke_messages: []
      )
    end

    before do
      @clock = 0.0
      @prepared = nil
      @queue = []
      @casts = []
      @charged = []
      base = Time.at(1_700_000_000)
      allow(Time).to receive(:now) { base + @clock }
      allow(XMLData).to receive(:prepared_spell) { @prepared ? 'Some Spell' : 'None' }
      allow(drca).to receive(:checkprep) { @prepared ? 'Some Spell' : 'None' }
      allow(drc).to receive(:pause) { |seconds = 1| advance(seconds.to_f) }
      allow(drca).to receive(:pause) { |seconds = 1| advance(seconds.to_f) }
      allow(drc).to receive(:get?) do
        deliver
        buffer.shift
      end
      allow(drc).to receive(:put) do |message|
        sent << message
        answer_at = [@clock < @stall_end ? @stall_end : @clock, @queue.map(&:first).max || 0.0].max
        @queue << [answer_at, message]
      end
      allow(drca).to receive(:waitcastrt?)
      allow(drca).to receive(:normalize_cambrinth_items)
      allow(drca).to receive(:check_to_harness).and_return(false)
      allow(drca).to receive(:charge_cambrinth_items) { @charged << @prepared }
      allow(DRCMM).to receive(:update_astral_data) { |data, _settings| data }
      allow(DRSpells).to receive(:active_spells).and_return({})
    end

    def advance(seconds)
      @clock += seconds
      deliver
    end

    # Answer every command whose turn has come, in the order it was sent.
    def deliver
      while @queue.first && @queue.first.first <= @clock + 1e-9
        _at, message = @queue.shift
        case message
        when 'release spell'
          arrive(@prepared ? 'You let your concentration lapse.' : "You aren't preparing a spell.")
          @prepared = nil
        when 'release mana'
          arrive("You aren't harnessing any mana.")
        when /\Aprep (\w+)/
          if @prepared
            arrive('You are already preparing a spell.')
          else
            @prepared = Regexp.last_match(1)
            arrive('You begin to chant.')
          end
        when 'cast'
          if @prepared
            @casts << @prepared
            @prepared = nil
            arrive('You gesture.')
          else
            arrive("You don't have a spell prepared!")
          end
        end
      end
    end

    def cast(abbrev)
      Flags.reset!
      drca.cast_spell?({ 'abbrev' => abbrev, 'mana' => 5, 'cast' => 'cast', 'before' => [], 'after' => [] }, settings)
    end

    [35, 60, 80].each do |stall|
      it "casts the second call's own spell, and leaves nothing prepared, after a #{stall} s stall" do
        @stall_end = stall.to_f
        first = cast('fb')
        advance(0.5)
        second = cast('ws')
        advance(200)
        expect([first, second]).to eq([false, true])
        expect(@casts).to eq(['ws'])
        expect(@charged).to eq(['ws'])
        expect(@prepared).to be_nil
      end
    end

    it 'casts both spells when the stall ends before the first prep times out' do
      @stall_end = 10.0
      expect([cast('fb'), cast('ws')]).to eq([true, true])
      expect(@casts).to eq(%w[fb ws])
      expect(sent).not_to include('release spell')
    end
  end
end
