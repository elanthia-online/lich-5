# frozen_string_literal: true

require_relative '../../../spec_helper'

# drvariables publishes the $MANA_MAP global that perc_mana and
# parse_mana_message read; it is a pure constants file, so requiring it here is
# safe.
require File.join(LIB_DIR, 'dragonrealms', 'drinfomon', 'drvariables.rb')

# Ensure XMLData has prepared_spell accessor for tests
unless XMLData.respond_to?(:prepared_spell=)
  XMLData.singleton_class.attr_accessor(:prepared_spell)
end

# Helper to extract bold messages from Lich::Messaging captures
def bold_messages
  Lich::Messaging.messages.select { |m| m[:type] == 'bold' }.map { |m| m[:message] }
end

# Override get_data for this spec with DRCA-specific data (barb_abilities)
def get_data(_type)
  @mock_data ||= OpenStruct.new(
    prep_messages: ['You begin to', 'But you\'ve already prepared', 'Your desire to prepare this offensive spell suddenly slips away', 'Something in the area interferes with your spell preparations', 'You seem to have forgotten this spell'],
    cast_messages: ['You gesture', 'Your target pattern dissipates'],
    invoke_messages: ['Your cambrinth absorbs', 'you find it too clumsy', 'Invoke what?'],
    charge_messages: ['Your cambrinth absorbs all of the energy', 'You are in no condition to do that', 'You\'ll have to hold it', 'you find it too clumsy'],
    segue_messages: ['You segue', 'You must be performing a cyclic spell to segue from', 'It is too soon to segue'],
    khri_preps: ['You focus your mind', 'Your mind and body are willing', 'Your body is willing'],
    spell_data: {},
    barb_abilities: {
      'Famine' => { 'type' => 'meditation', 'start_command' => 'meditate famine', 'activated_message' => 'You feel hungry' }
    }
  )
end

# Load the module under test (common.rb provides DRC.capture_reply)
require File.join(LIB_DIR, 'dragonrealms', 'commons', 'common.rb')
require_relative '../../../../lib/dragonrealms/commons/common-arcana'

DRCA = Lich::DragonRealms::DRCA unless defined?(DRCA)

RSpec.describe Lich::DragonRealms::DRCA do
  before(:each) do
    Lich::Messaging.clear_messages!
    DRSpells.active_spells = {}
    Flags.reset!
    # cast? stores the backfire flag in module state; start each example clean
    DRCA.instance_variable_set(:@backfired_status, false)
    allow(DRCMM).to receive(:update_astral_data) { |data, _settings| data }
    allow(DRC).to receive(:bput).and_return('default')
  end

  # ----------------------------------------------
  # Constants
  # ----------------------------------------------
  describe 'constants' do
    it 'freezes CYCLIC_RELEASE_SUCCESS_PATTERNS' do
      expect(DRCA::CYCLIC_RELEASE_SUCCESS_PATTERNS).to be_frozen
    end

    it 'freezes INFUSE_OM_SUCCESS_PATTERNS' do
      expect(DRCA::INFUSE_OM_SUCCESS_PATTERNS).to be_frozen
    end

    it 'freezes INFUSE_OM_FAILURE_PATTERNS' do
      expect(DRCA::INFUSE_OM_FAILURE_PATTERNS).to be_frozen
    end

    it 'freezes WIELD_FOCUS_SUCCESS_PATTERNS' do
      expect(DRCA::WIELD_FOCUS_SUCCESS_PATTERNS).to be_frozen
    end

    it 'freezes WIELD_FOCUS_FAILURE_PATTERNS' do
      expect(DRCA::WIELD_FOCUS_FAILURE_PATTERNS).to be_frozen
    end

    it 'freezes SHEATHE_FOCUS_SUCCESS_PATTERNS' do
      expect(DRCA::SHEATHE_FOCUS_SUCCESS_PATTERNS).to be_frozen
    end

    it 'freezes SHEATHE_FOCUS_FAILURE_PATTERNS' do
      expect(DRCA::SHEATHE_FOCUS_FAILURE_PATTERNS).to be_frozen
    end

    it 'defines retry limits as positive integers' do
      expect(DRCA::INFUSE_OM_MAX_RETRIES).to be_a(Integer).and be > 0
      expect(DRCA::PREPARE_MAX_RETRIES).to be_a(Integer).and be > 0
      expect(DRCA::CAST_MAX_RETRIES).to be_a(Integer).and be > 0
      expect(DRCA::BARB_BUFF_MAX_RETRIES).to be_a(Integer).and be > 0
      expect(DRCA::STOW_FOCUS_MAX_RETRIES).to be_a(Integer).and be > 0
    end

    it 'contains regex patterns in CYCLIC_RELEASE_SUCCESS_PATTERNS' do
      DRCA::CYCLIC_RELEASE_SUCCESS_PATTERNS.each do |pattern|
        expect(pattern).to be_a(Regexp)
      end
    end

    it 'freezes STARLIGHT_MESSAGES' do
      expect(DRCA::STARLIGHT_MESSAGES).to be_frozen
    end

    it 'freezes CHARGE_LEVELS' do
      expect(DRCA::CHARGE_LEVELS).to be_frozen
    end

    it 'freezes USELESS_RUNESTONE_PATTERNS' do
      expect(DRCA::USELESS_RUNESTONE_PATTERNS).to be_frozen
    end

    it 'freezes GET_RUNESTONE_SUCCESS_PATTERNS' do
      expect(DRCA::GET_RUNESTONE_SUCCESS_PATTERNS).to be_frozen
    end

    it 'freezes GET_RUNESTONE_FAILURE_PATTERNS' do
      expect(DRCA::GET_RUNESTONE_FAILURE_PATTERNS).to be_frozen
    end

    it 'defines named capture patterns' do
      expect(DRCA::SYMBIOSIS_PATTERN).to be_a(Regexp)
      expect(DRCA::DISCERN_SORCERY_PATTERN).to be_a(Regexp)
      expect(DRCA::DISCERN_FULL_PATTERN).to be_a(Regexp)
      expect(DRCA::PERC_MANA_START_PATTERN).to be_a(Regexp)
      expect(DRCA::PERC_MANA_END_PATTERN).to be_a(Regexp)
    end
  end

  # ----------------------------------------------
  # infuse_om
  # ----------------------------------------------
  describe '.infuse_om' do
    it 'returns early when Osrel Meraud is not active' do
      DRSpells.active_spells = {}
      expect(DRC).not_to receive(:bput).with(/infuse om/, anything, anything)
      DRCA.infuse_om(true, 10)
    end

    it 'returns early when Osrel Meraud is at or above 90' do
      DRSpells.active_spells = { 'Osrel Meraud' => 91 }
      expect(DRC).not_to receive(:bput).with(/infuse om/, anything, anything)
      DRCA.infuse_om(true, 10)
    end

    it 'returns early when amount is nil' do
      DRSpells.active_spells = { 'Osrel Meraud' => 50 }
      expect(DRC).not_to receive(:bput).with(/infuse om/, anything, anything)
      DRCA.infuse_om(true, nil)
    end

    it 'stops infusing after a successful full-capacity response without looping' do
      DRSpells.active_spells = { 'Osrel Meraud' => 50 }
      allow(DRStats).to receive(:mana).and_return(100)
      allow(DRC).to receive(:bput).with(/infuse om/, anything, anything).and_return('having reached its full capacity')
      DRCA.infuse_om(false, 10)
      # No exception means it didn't infinite loop
    end

    it 'gives up after INFUSE_OM_MAX_RETRIES' do
      DRSpells.active_spells = { 'Osrel Meraud' => 50 }
      allow(DRStats).to receive(:mana).and_return(100)
      allow(DRC).to receive(:bput).with(/infuse om/, anything, anything).and_return('as if it hungers for more')
      DRCA.infuse_om(false, 10)
      expect(bold_messages.any? { |m| m.include?('infuse_om exhausted') }).to be true
    end
  end

  # ----------------------------------------------
  # harness? / harness_mana
  # ----------------------------------------------
  describe '.harness?' do
    it 'returns truthy on success' do
      allow(DRC).to receive(:bput).with(/harness/, anything, anything).and_return('You tap into')
      expect(DRCA.harness?(10)).to be_truthy
    end

    it 'returns falsy on failure' do
      allow(DRC).to receive(:bput).with(/harness/, anything, anything).and_return('Strain though you may')
      expect(DRCA.harness?(10)).to be_falsy
    end
  end

  describe '.harness_mana' do
    it 'stops on first failure' do
      call_count = 0
      allow(DRC).to receive(:bput).with(/harness/, anything, anything) do
        call_count += 1
        call_count == 1 ? 'You tap into' : 'Strain though you may'
      end
      DRCA.harness_mana([10, 20, 30])
      expect(call_count).to eq(2)
    end
  end

  # ----------------------------------------------
  # activate_barb_buff?
  # ----------------------------------------------
  describe '.activate_barb_buff?' do
    it 'returns true when ability is already active' do
      DRSpells.active_spells = { 'Famine' => 300 }
      expect(DRCA.activate_barb_buff?('Famine')).to be true
    end

    it 'returns false when max retries exhausted' do
      DRSpells.active_spells = {}
      allow(DRC).to receive(:bput).with('meditate famine', anything, anything, anything, anything, anything, anything, anything, anything, anything).and_return('You must be unengaged')
      result = DRCA.activate_barb_buff?('Famine', 20, false, retries: 0)
      expect(result).to be false
      expect(bold_messages.any? { |m| m.include?('activate_barb_buff? exhausted') }).to be true
    end

    it 'returns true on successful activation' do
      DRSpells.active_spells = {}
      allow(DRC).to receive(:bput).with('meditate famine', anything, anything, anything, anything, anything, anything, anything, anything, anything).and_return('You feel hungry')
      result = DRCA.activate_barb_buff?('Famine', nil, false)
      expect(result).to be true
    end
  end

  # ----------------------------------------------
  # prepare?
  # ----------------------------------------------
  describe '.prepare?' do
    it 'returns false for nil abbrev' do
      expect(DRCA.prepare?(nil, 10)).to be false
    end

    it 'returns match on successful prep' do
      allow(DRC).to receive(:bput).with(/prepare/, anything).and_return('You begin to')
      result = DRCA.prepare?('fireball', 10)
      expect(result).to eq('You begin to')
    end

    it 'retries on offensive spell slip and gives up at 0 retries' do
      allow(DRC).to receive(:bput).with(/prepare/, anything).and_return('Your desire to prepare this offensive spell suddenly slips away')
      result = DRCA.prepare?('fireball', 10, false, 'prepare', false, nil, false, nil, retries: 0)
      expect(result).to be false
      expect(bold_messages.any? { |m| m.include?('prepare? exhausted') }).to be true
    end

    it 'returns false on area interference' do
      allow(DRC).to receive(:bput).with(/prepare/, anything).and_return('Something in the area interferes with your spell preparations')
      expect(DRCA.prepare?('fireball', 10)).to be false
    end
  end

  # ----------------------------------------------
  # adversarial: the shared guard that compiles player-supplied messages. Hostile
  # inputs must be dropped (nil), never crash and never compile to // (which would
  # match every line and corrupt bput).
  # ----------------------------------------------
  describe '#custom_message_pattern (shared guard)' do
    it 'drops nil' do
      expect(DRCA.custom_message_pattern(nil)).to be_nil
    end

    it 'drops non-string types (number, array, hash, boolean) rather than crashing' do
      [42, ['a message'], { 'from' => 'to' }, true].each do |hostile|
        expect(DRCA.custom_message_pattern(hostile)).to be_nil
      end
    end

    it 'drops empty and whitespace-only strings so they cannot compile to //' do
      ['', '   ', "\t", "\n ", " \t\n "].each do |blank|
        expect(DRCA.custom_message_pattern(blank)).to be_nil
      end
    end

    it 'drops invalid regular expressions instead of raising' do
      ['oops(', 'a[b', '*repeat', '(?<broken'].each do |malformed|
        expect { DRCA.custom_message_pattern(malformed) }.not_to raise_error
        expect(DRCA.custom_message_pattern(malformed)).to be_nil
      end
    end

    it 'compiles a valid message case-insensitively' do
      pattern = DRCA.custom_message_pattern('Your Focus Hums')
      expect(pattern).to be_a(Regexp)
      expect('your focus hums loudly').to match(pattern)
      expect('YOUR FOCUS HUMS').to match(pattern)
    end

    it 'trims surrounding whitespace so an accidental yaml space still matches' do
      pattern = DRCA.custom_message_pattern("   You murmur   ")
      expect(pattern.source).to eq('You murmur')
      expect('You murmur an incantation').to match(pattern)
    end

    it 'preserves regex metacharacters supplied by the player' do
      pattern = DRCA.custom_message_pattern('You (cup|wave) your (left|right) hand')
      expect('You cup your left hand').to match(pattern)
      expect('You wave your right hand').to match(pattern)
    end

    # A pattern that can match without consuming any text is satisfied by every
    # line bput reads, exactly like the blank pattern above: bput would return
    # the first unrelated line (or '') as if it were the expected message.
    it 'drops patterns that match the empty string (they match every line)' do
      ['.*', 'a*', 'You|', '|You', 'You||Me', '()', '(?:)', '^', '$', '\A', '\z', '\Z', '\B',
       '(You)?', '\s*', ' .* ', '[a-z]*', 'x{0,3}', '(?i)x*', '^$', '\A\z'].each do |matches_empty|
        expect(DRCA.custom_message_pattern(matches_empty)).to be_nil, "expected #{matches_empty.inspect} to be dropped"
      end
    end

    it 'drops patterns that only assert a position without consuming text' do
      ['\b', '(?=.)', '(?!zzz)', '(?<=.)', '(?<!zzz)', 'You|\b', '\b|You', 'zzz|(?=.)'].each do |zero_width|
        expect(DRCA.custom_message_pattern(zero_width)).to be_nil, "expected #{zero_width.inspect} to be dropped"
      end
    end

    # A lookaround for a common letter or punctuation mark still matches
    # almost every line with an empty match, so the probe must contain them.
    it 'drops lookarounds for common letters, digits and punctuation' do
      ['(?=e)', 'zzz|(?=e)', '(?=th)', '(?=,)', '(?<=,)', "(?=')", '(?=-)', '(?=\\d)', 'You|(?=Y)'].each do |zero_width|
        expect(DRCA.custom_message_pattern(zero_width)).to be_nil, "expected #{zero_width.inspect} to be dropped"
      end
    end

    # Game lines usually end in a period and often hold a double space, so a
    # lookaround for either context still makes an empty match on most lines.
    it 'drops lookarounds for a line-final period or a double space' do
      ['(?<=\\.)$', '(?=\\.$)', '(?=  )', 'zzz|(?<=\\.)$'].each do |zero_width|
        expect(DRCA.custom_message_pattern(zero_width)).to be_nil, "expected #{zero_width.inspect} to be dropped"
      end
    end

    it 'drops a lookahead or lookbehind for any printable ASCII character' do
      (33..126).map(&:chr).each do |char|
        ["(?=#{Regexp.escape(char)})", "(?<=#{Regexp.escape(char)})"].each do |zero_width|
          expect(DRCA.custom_message_pattern(zero_width)).to be_nil, "expected #{zero_width.inspect} to be dropped"
          # Case-sensitive too, as a player can write (?-i) in the message.
          expect(DRCA.zero_width_pattern?(Regexp.new(zero_width))).to be(true), "expected case-sensitive #{zero_width.inspect} to be flagged"
        end
      end
    end

    # A non-ASCII probe would raise Encoding::CompatibilityError (not a
    # RegexpError) against a binary pattern carrying high bytes.
    it 'keeps a binary pattern with high bytes without raising' do
      expect(DRCA::ZERO_WIDTH_PROBE).to be_ascii_only
      message = "caf#{0xE9.chr} hums".b
      pattern = DRCA.custom_message_pattern(message)
      expect(pattern).to be_a(Regexp)
      expect(message).to match(pattern)
    end

    it 'keeps anchored, bounded and optional-suffix patterns that always consume text' do
      {
        '^You murmur'                => 'You murmur softly',
        'hums$'                      => 'Your focus hums',
        '\bfocus\b'                  => 'Your focus hums',
        'Your focus( hums)?'         => 'Your focus glows',
        'You (cup|wave)?'            => 'You raise a hand',
        'x+'                         => 'a box',
        '(?=Your)Your focus'         => 'Your focus hums',
        'Flames wreathe your hands.' => 'Flames wreathe your hands.'
      }.each do |message, line|
        pattern = DRCA.custom_message_pattern(message)
        expect(pattern).to be_a(Regexp), "expected #{message.inspect} to be kept"
        expect(line).to match(pattern)
        expect(pattern.match(line)[0]).not_to be_empty
      end
    end
  end

  # ----------------------------------------------
  # adversarial: the merge helper. A mix of valid/invalid/hostile customs must
  # yield base + only-the-valid patterns, in order, without mutating the base.
  # ----------------------------------------------
  describe '#with_custom_messages (merge helper)' do
    it 'appends only the valid custom patterns, in order, after the base list' do
      result = DRCA.with_custom_messages(['base one', 'base two'], 'first', '', 'bad(', nil, 42, 'second')
      expect(result[0, 2]).to eq(['base one', 'base two'])
      customs = result[2..]
      expect(customs).to all(be_a(Regexp))
      expect(customs.map(&:source)).to eq(%w[first second])
    end

    it 'returns the base list unchanged when no custom message is valid' do
      expect(DRCA.with_custom_messages(['only base'], nil, '', '   ', 5)).to eq(['only base'])
    end

    it 'drops a match-everything custom but keeps the valid ones around it' do
      result = DRCA.with_custom_messages(['base'], 'first', '.*', '\b', 'You|', 'second')
      expect(result.first).to eq('base')
      expect(result.drop(1).map(&:source)).to eq(%w[first second])
    end

    it 'does not mutate the base list it was given' do
      base = ['do not touch']
      DRCA.with_custom_messages(base, 'added')
      expect(base).to eq(['do not touch'])
    end

    it 'keeps a custom that duplicates a built-in (dedup is left to config validation)' do
      result = DRCA.with_custom_messages(['You gesture'], 'You gesture')
      expect(result[0]).to eq('You gesture')
      expect(result[1]).to be_a(Regexp)
      expect(result[1].source).to eq('You gesture')
    end
  end

  # ----------------------------------------------
  # custom invoke message: per-character custom_invoke_message (single), appended
  # to the built-in list by #invoke_messages (dropped if blank/invalid)
  # ----------------------------------------------
  describe 'custom invoke message (custom_invoke_message key)' do
    it 'returns just the built-in list when no custom message is set' do
      allow(DRCA).to receive(:get_settings).and_return(OpenStruct.new)
      expect(DRCA.invoke_messages).to eq(get_data('spells').invoke_messages)
    end

    it 'appends a valid custom_invoke_message as a case-insensitive pattern' do
      allow(DRCA).to receive(:get_settings).and_return(OpenStruct.new(custom_invoke_message: 'Your artifact hums'))
      result = DRCA.invoke_messages
      expect(result).to include('Your cambrinth absorbs') # built-in string preserved
      pattern = result.find { |m| m.is_a?(Regexp) && m.source == 'Your artifact hums' }
      expect(pattern).not_to be_nil
      expect(pattern.options & Regexp::IGNORECASE).not_to eq(0) # matches like the built-ins
    end

    it 'drops a blank custom_invoke_message so it cannot compile to // (match anything)' do
      allow(DRCA).to receive(:get_settings).and_return(OpenStruct.new(custom_invoke_message: '   '))
      expect(DRCA.invoke_messages).to eq(get_data('spells').invoke_messages)
    end

    it 'drops a custom_invoke_message (per-character or per-spell) that matches every line' do
      allow(DRCA).to receive(:get_settings).and_return(OpenStruct.new(custom_invoke_message: '^'))
      expect(DRCA.invoke_messages('\b')).to eq(get_data('spells').invoke_messages)
    end

    it 'drops a malformed-regex custom_invoke_message instead of raising in bput' do
      allow(DRCA).to receive(:get_settings).and_return(OpenStruct.new(custom_invoke_message: 'bad(regex'))
      expect { DRCA.invoke_messages }.not_to raise_error
      expect(DRCA.invoke_messages).to eq(get_data('spells').invoke_messages)
    end

    it 'merges the per-character setting and a per-spell custom invoke message' do
      allow(DRCA).to receive(:get_settings).and_return(OpenStruct.new(custom_invoke_message: 'Your focus hums'))
      result = DRCA.invoke_messages('The runestone flares')
      expect(result.any? { |m| m.is_a?(Regexp) && m.source == 'Your focus hums' }).to be true
      expect(result.any? { |m| m.is_a?(Regexp) && m.source == 'The runestone flares' }).to be true
    end

    it 'drops a list given under the singular key (it is a single string) rather than misapplying it' do
      allow(DRCA).to receive(:get_settings).and_return(OpenStruct.new(custom_invoke_message: %w[one two]))
      expect(DRCA.invoke_messages).to eq(get_data('spells').invoke_messages)
    end

    # End-to-end: exercise invoke / prepare? through the REAL invoke_messages
    # (no stubbing the method under test), proving the configured message reaches bput.
    it 'invoke feeds the real merged messages (built-ins + per-character setting) to bput' do
      allow(DRCA).to receive(:get_settings).and_return(OpenStruct.new(custom_invoke_message: 'Your artifact hums'))
      captured = nil
      allow(DRC).to receive(:bput).with(/^invoke my cambrinth/, anything, 'Invoke what?') { |_cmd, matches, _fallback| captured = matches; 'Your cambrinth absorbs' }
      DRCA.invoke('cambrinth', nil, nil)
      expect(captured).to include('Invoke what?') # a built-in invoke message
      expect(captured.any? { |m| m.is_a?(Regexp) && m.source == 'Your artifact hums' }).to be true
    end

    it 'runestone prepare feeds the real merged messages (built-ins + per-character + per-spell) to bput' do
      allow(DRCA).to receive(:get_settings).and_return(OpenStruct.new(custom_invoke_message: 'Your artifact hums'))
      captured = nil
      allow(DRC).to receive(:bput).with(/^prepare my rune/, anything) { |_cmd, matches| captured = matches; 'Your cambrinth absorbs' }
      DRCA.prepare?('fireball', 10, false, 'prepare', false, 'rune', false, nil, custom_invoke_message: 'The runestone flares')
      expect(captured).to include('Invoke what?') # built-in
      expect(captured.any? { |m| m.is_a?(Regexp) && m.source == 'Your artifact hums' }).to be true # per-character
      expect(captured.any? { |m| m.is_a?(Regexp) && m.source == 'The runestone flares' }).to be true # per-spell
    end
  end

  # ----------------------------------------------
  # per-spell custom_prep_message / custom_cast_message / custom_invoke_message keys
  # (declared in a spell's waggle entry): validated and appended to the built-in
  # prep / cast / invoke messages by prepare? / cast?
  # ----------------------------------------------
  describe 'per-spell custom_prep_message / custom_cast_message / custom_invoke_message keys' do
    let(:cast_spell_settings) do
      OpenStruct.new(
        cambrinth_items: [{ 'name' => nil }],
        cambrinth: 'armband',
        cambrinth_cap: 50,
        stored_cambrinth: false,
        use_harness_when_arcana_locked: false,
        dedicated_camb_use: nil,
        cambrinth_invoke_exact_amount: nil,
        custom_spell_prep: 'GLOBAL PREP FALLBACK'
      )
    end

    it 'appends a valid custom_prep_message as a case-insensitive pattern' do
      captured = nil
      allow(DRC).to receive(:bput).with(/^prepare fireball/, anything) { |_cmd, matches| captured = matches; 'You begin to' }
      DRCA.prepare?('fireball', 10, false, 'prepare', false, nil, false, 'You murmur an incantation')
      expect(captured).to include('You begin to') # built-in prep message still present
      pattern = captured.find { |m| m.is_a?(Regexp) && m.source == 'You murmur an incantation' }
      expect(pattern).not_to be_nil
      expect(pattern.options & Regexp::IGNORECASE).not_to eq(0)
    end

    it 'drops a blank custom_prep_message instead of matching every line' do
      captured = nil
      allow(DRC).to receive(:bput).with(/^prepare fireball/, anything) { |_cmd, matches| captured = matches; 'You begin to' }
      DRCA.prepare?('fireball', 10, false, 'prepare', false, nil, false, '   ')
      expect(captured).to eq(get_data('spells').prep_messages)
    end

    it 'drops a custom_prep_message that matches the empty string instead of matching every line' do
      captured = nil
      allow(DRC).to receive(:bput).with(/^prepare fireball/, anything) { |_cmd, matches| captured = matches; 'You begin to' }
      DRCA.prepare?('fireball', 10, false, 'prepare', false, nil, false, '.*', custom_spell_prep: 'You murmur|')
      expect(captured).to eq(get_data('spells').prep_messages)
    end

    it 'drops a malformed-regex custom_prep_message instead of crashing' do
      captured = nil
      allow(DRC).to receive(:bput).with(/^prepare fireball/, anything) { |_cmd, matches| captured = matches; 'You begin to' }
      expect { DRCA.prepare?('fireball', 10, false, 'prepare', false, nil, false, 'oops(') }.not_to raise_error
      expect(captured).to eq(get_data('spells').prep_messages)
    end

    it 'cast_spell sources custom_prep_message from the spell data' do
      data = { 'abbrev' => 'fb', 'mana' => 10, 'cambrinth' => [5], 'prep_time' => 0, 'custom_prep_message' => 'PER SPELL PREP' }
      captured_prep = nil
      allow(DRCA).to receive(:prepare?) { |*args, **_kwargs| captured_prep = args[7]; 'You begin to' }
      allow(DRCA).to receive(:cast?).and_return(true)
      allow(DRCA).to receive(:find_charge_invoke_stow)
      DRCA.cast_spell(data, cast_spell_settings)
      expect(captured_prep).to eq('PER SPELL PREP')
    end

    it 'cast_spell passes the global custom_spell_prep to prepare? as the validated fallback' do
      data = { 'abbrev' => 'fb', 'mana' => 10, 'cambrinth' => [5], 'prep_time' => 0 }
      captured = nil
      allow(DRCA).to receive(:prepare?) { |*_args, **kwargs| captured = kwargs[:custom_spell_prep]; 'You begin to' }
      allow(DRCA).to receive(:cast?).and_return(true)
      allow(DRCA).to receive(:find_charge_invoke_stow)
      DRCA.cast_spell(data, cast_spell_settings)
      expect(captured).to eq('GLOBAL PREP FALLBACK')
    end

    # Regression (CodeRabbit P2): a blank/invalid per-spell message must NOT
    # suppress a valid global custom_spell_prep. They are validated independently.
    it 'still applies a valid global custom_spell_prep when the per-spell message is blank' do
      captured = nil
      allow(DRC).to receive(:bput).with(/^prepare fireball/, anything) { |_cmd, matches| captured = matches; 'You begin to' }
      DRCA.prepare?('fireball', 10, false, 'prepare', false, nil, false, '   ', custom_spell_prep: 'Valid global prep')
      expect(captured.any? { |m| m.is_a?(Regexp) && m.source == 'Valid global prep' }).to be true
    end

    it 'still applies a valid global custom_spell_prep when the per-spell message is invalid regex' do
      captured = nil
      allow(DRC).to receive(:bput).with(/^prepare fireball/, anything) { |_cmd, matches| captured = matches; 'You begin to' }
      DRCA.prepare?('fireball', 10, false, 'prepare', false, nil, false, 'bad(', custom_spell_prep: 'Valid global prep')
      expect(captured.any? { |m| m.is_a?(Regexp) && m.source == 'Valid global prep' }).to be true
    end

    it 'appends a valid custom_cast_message as a case-insensitive pattern' do
      captured = nil
      allow(DRC).to receive(:bput).with('cast', anything) { |_cmd, matches| captured = matches; 'You gesture' }
      DRCA.cast?('cast', false, [], [], 'A rare shimmer surrounds you')
      expect(captured).to include('You gesture') # built-in cast message still present
      pattern = captured.find { |m| m.is_a?(Regexp) && m.source == 'A rare shimmer surrounds you' }
      expect(pattern).not_to be_nil
      expect(pattern.options & Regexp::IGNORECASE).not_to eq(0)
    end

    it 'drops a blank custom_cast_message instead of matching every line' do
      captured = nil
      allow(DRC).to receive(:bput).with('cast', anything) { |_cmd, matches| captured = matches; 'You gesture' }
      DRCA.cast?('cast', false, [], [], '   ')
      expect(captured).to eq(get_data('spells').cast_messages)
    end

    it 'drops a custom_cast_message that matches the empty string instead of matching every line' do
      captured = nil
      allow(DRC).to receive(:bput).with('cast', anything) { |_cmd, matches| captured = matches; 'You gesture' }
      DRCA.cast?('cast', false, [], [], '(A rare shimmer)?')
      expect(captured).to eq(get_data('spells').cast_messages)
    end

    it 'drops a malformed-regex custom_cast_message instead of crashing' do
      captured = nil
      allow(DRC).to receive(:bput).with('cast', anything) { |_cmd, matches| captured = matches; 'You gesture' }
      expect { DRCA.cast?('cast', false, [], [], 'oops(') }.not_to raise_error
      expect(captured).to eq(get_data('spells').cast_messages)
    end

    it 'cast_spell sources custom_cast_message from the spell data' do
      data = { 'abbrev' => 'fb', 'mana' => 10, 'cambrinth' => [5], 'prep_time' => 0, 'custom_cast_message' => 'PER SPELL CAST' }
      captured_cast = nil
      allow(DRCA).to receive(:prepare?).and_return('You begin to')
      allow(DRCA).to receive(:cast?) { |*args| captured_cast = args[4]; true }
      allow(DRCA).to receive(:find_charge_invoke_stow)
      DRCA.cast_spell(data, cast_spell_settings)
      expect(captured_cast).to eq('PER SPELL CAST')
    end

    it 'cast_spell sources custom_invoke_message from the spell data' do
      data = { 'abbrev' => 'fb', 'mana' => 10, 'cambrinth' => [5], 'prep_time' => 0, 'custom_invoke_message' => 'PER SPELL INVOKE' }
      captured = nil
      allow(DRCA).to receive(:prepare?) { |*_args, **kwargs| captured = kwargs[:custom_invoke_message]; 'You begin to' }
      allow(DRCA).to receive(:cast?).and_return(true)
      allow(DRCA).to receive(:find_charge_invoke_stow)
      DRCA.cast_spell(data, cast_spell_settings)
      expect(captured).to eq('PER SPELL INVOKE')
    end

    it 'ignores a non-string custom_prep_message without crashing prepare?' do
      captured = nil
      allow(DRC).to receive(:bput).with(/^prepare fireball/, anything) { |_cmd, matches| captured = matches; 'You begin to' }
      expect { DRCA.prepare?('fireball', 10, false, 'prepare', false, nil, false, 42) }.not_to raise_error
      expect(captured).to eq(get_data('spells').prep_messages)
    end

    it 'ignores a non-string custom_cast_message without crashing cast?' do
      captured = nil
      allow(DRC).to receive(:bput).with('cast', anything) { |_cmd, matches| captured = matches; 'You gesture' }
      expect { DRCA.cast?('cast', false, [], [], %w[not a string]) }.not_to raise_error
      expect(captured).to eq(get_data('spells').cast_messages)
    end

    it 'for a runestone spell, applies custom_invoke_message but ignores custom_prep_message' do
      allow(DRCA).to receive(:get_settings).and_return(OpenStruct.new)
      captured = nil
      allow(DRC).to receive(:bput).with(/^prepare my rune/, anything) { |_cmd, matches| captured = matches; 'Your cambrinth absorbs' }
      DRCA.prepare?('fireball', 10, false, 'prepare', false, 'rune', false, 'PREP IS INERT HERE', custom_invoke_message: 'The runestone flares')
      expect(captured.any? { |m| m.is_a?(Regexp) && m.source == 'The runestone flares' }).to be true
      expect(captured.any? { |m| m.is_a?(Regexp) && m.source == 'PREP IS INERT HERE' }).to be false
    end
  end

  # ----------------------------------------------
  # spell_preparing / spell_prepared? / spell_preparing?
  # ----------------------------------------------
  describe '.spell_preparing' do
    it 'returns nil when no spell prepared' do
      XMLData.prepared_spell = 'None'
      expect(DRCA.spell_preparing).to be_nil
    end

    it 'returns nil for empty string' do
      XMLData.prepared_spell = ''
      expect(DRCA.spell_preparing).to be_nil
    end

    it 'returns the spell name when preparing' do
      XMLData.prepared_spell = 'Fire Ball'
      expect(DRCA.spell_preparing).to eq('Fire Ball')
    end
  end

  describe '.spell_preparing?' do
    it 'returns false when not preparing' do
      XMLData.prepared_spell = 'None'
      expect(DRCA.spell_preparing?).to be false
    end

    it 'returns true when preparing' do
      XMLData.prepared_spell = 'Fire Ball'
      expect(DRCA.spell_preparing?).to be true
    end
  end

  describe '.prep_confirmed?' do
    let(:polls) { (DRCA::PREP_CONFIRM_WAIT_SECONDS / DRCA::PREP_CONFIRM_POLL_SECONDS).round }
    let(:not_casting) { "DRCA: no prep reply was recognised for 'fb' and no spell is being prepared - not casting" }

    before { allow(DRCA).to receive(:pause) }

    it 'returns false for a failed prep without reading the indicator, waiting or releasing' do
      expect(XMLData).not_to receive(:prepared_spell)
      expect(DRCA.prep_confirmed?(false, 'fb')).to be false
      expect(DRCA).not_to have_received(:pause)
      expect(DRC).not_to have_received(:bput)
      expect(bold_messages).to be_empty
    end

    it 'returns true for a matched prep message without reading the indicator or waiting' do
      expect(XMLData).not_to receive(:prepared_spell)
      expect(DRCA.prep_confirmed?('You begin to', 'fb')).to be true
      expect(DRCA).not_to have_received(:pause)
    end

    it "returns true for '' at once when a spell already shows as prepared" do
      allow(XMLData).to receive(:prepared_spell).and_return('Fire Ball')
      expect(DRCA.prep_confirmed?('', 'fb')).to be true
      expect(DRCA).not_to have_received(:pause)
      expect(DRC).not_to have_received(:bput)
      expect(bold_messages).to be_empty
    end

    it "returns true for '' when the spell shows as prepared partway through the wait" do
      allow(XMLData).to receive(:prepared_spell).and_return('None', 'None', 'None', 'Fire Ball')
      expect(DRCA.prep_confirmed?('', 'fb')).to be true
      expect(DRCA).to have_received(:pause).with(DRCA::PREP_CONFIRM_POLL_SECONDS).exactly(3).times
    end

    it "returns true for '' when the spell shows as prepared only on the check after the last pause" do
      allow(XMLData).to receive(:prepared_spell).and_return(*Array.new(polls, 'None'), 'Fire Ball')
      expect(DRCA.prep_confirmed?('', 'fb')).to be true
      expect(DRCA).to have_received(:pause).exactly(polls).times
      expect(bold_messages).to be_empty
    end

    it "returns false for '' after a bounded wait, saying why, when no spell shows as prepared" do
      allow(XMLData).to receive(:prepared_spell).and_return('None')
      expect(DRCA.prep_confirmed?('', 'fb')).to be false
      expect(DRCA).to have_received(:pause).with(DRCA::PREP_CONFIRM_POLL_SECONDS).exactly(polls).times
      expect(bold_messages).to eq([not_casting])
    end

    # A prep still queued behind a server stall is cancelled in order by the
    # release, instead of being left for the next caller to cast as its own.
    it "sends release spell, after the wait, when it rejects ''" do
      allow(XMLData).to receive(:prepared_spell).and_return('None')
      expect(DRCA).to receive(:pause).exactly(polls).times.ordered
      expect(DRC).to receive(:bput).with('release spell', 'You let your concentration lapse', "You aren't preparing a spell").once.ordered
      expect(DRCA.prep_confirmed?('', 'fb')).to be false
    end

    it "treats an empty indicator like 'None'" do
      allow(XMLData).to receive(:prepared_spell).and_return('')
      expect(DRCA.prep_confirmed?('', 'fb')).to be false
    end

    # No record shows whether the game sets the indicator for an invoke, so
    # '' after one carries on as it did before.
    it "returns true for '' after a runestone invoke without reading the indicator or waiting" do
      expect(XMLData).not_to receive(:prepared_spell)
      expect(DRCA.prep_confirmed?('', 'fb', command: 'invoke', runestone_name: 'rune')).to be true
      expect(DRCA.prep_confirmed?('', 'fb', runestone_name: 'rune')).to be true
      expect(DRCA).not_to have_received(:pause)
      expect(DRC).not_to have_received(:bput)
      expect(bold_messages).to be_empty
    end

    ['invoke', 'Invoke', ' invoke ', 'invoke my'].each do |command|
      it "returns true for '' after the invoke command #{command.inspect} without reading the indicator or waiting" do
        expect(XMLData).not_to receive(:prepared_spell)
        expect(DRCA.prep_confirmed?('', 'my tattoo', command: command)).to be true
        expect(DRCA).not_to have_received(:pause)
        expect(bold_messages).to be_empty
      end
    end

    it 'still returns false for a failed invoke' do
      expect(DRCA.prep_confirmed?(false, 'my tattoo', command: 'invoke', runestone_name: 'rune')).to be false
    end

    ['prep', 'invoker', 'reinvoke', nil].each do |command|
      it "applies the indicator rule to '' after the command #{command.inspect}" do
        allow(XMLData).to receive(:prepared_spell).and_return('None')
        expect(DRCA.prep_confirmed?('', 'fb', command: command)).to be false
        expect(DRCA).to have_received(:pause).exactly(polls).times
        expect(DRC).to have_received(:bput).with('release spell', anything, anything).once
        expect(bold_messages).to eq([not_casting])
      end
    end
  end

  # ----------------------------------------------
  # cast?
  # ----------------------------------------------
  describe '.cast?' do
    before(:each) do
      allow(DRC).to receive(:bput).with('cast', anything).and_return('You gesture')
      Flags.reset!
    end

    it 'returns true on successful cast' do
      expect(DRCA.cast?).to be true
    end

    it 'returns false when spell-fail flag set' do
      allow(DRC).to receive(:bput).and_return('default')
      allow(DRC).to receive(:bput).with('cast', anything).and_return('You gesture')
      allow(Flags).to receive(:[]).and_call_original
      allow(Flags).to receive(:[]).with('spell-fail').and_return(['Something is interfering with the spell'])
      expect(DRCA.cast?).to be false
    end

    it 'retries on cyclic-too-recent and gives up at 0 retries' do
      allow(DRC).to receive(:bput).with('cast', anything).and_return('You gesture')
      allow(Flags).to receive(:[]).and_call_original
      allow(Flags).to receive(:[]).with('cyclic-too-recent').and_return(['The mental strain'])
      result = DRCA.cast?('cast', false, [], [], retries: 0)
      expect(result).to be false
      expect(bold_messages.any? { |m| m.include?('cast? exhausted') }).to be true
    end

    it 'falls back from barrage on barrage-fail' do
      allow(DRC).to receive(:bput).with('barrage', anything).and_return('You gesture')
      allow(DRC).to receive(:bput).with('cast', anything).and_return('You gesture')
      allow(Flags).to receive(:[]).and_call_original
      allow(Flags).to receive(:[]).with('barrage-fail').and_return(['That was an invalid attack choice.'])
      result = DRCA.cast?('barrage', false, [], [])
      expect(result).to be_truthy
    end

    it 'gives up on barrage fallback at 0 retries' do
      allow(DRC).to receive(:bput).with('barrage', anything).and_return('You gesture')
      allow(Flags).to receive(:[]).and_call_original
      allow(Flags).to receive(:[]).with('barrage-fail').and_return(['That was an invalid attack choice.'])
      result = DRCA.cast?('barrage', false, [], [], retries: 0)
      expect(result).to be false
      expect(bold_messages.any? { |m| m.include?('barrage fallback exhausted') }).to be true
    end

    it 'releases mana and symbiosis on spell-fail with symbiosis' do
      allow(Flags).to receive(:[]).and_call_original
      allow(Flags).to receive(:[]).with('spell-fail').and_return(['Something is interfering'])
      allow(DRC).to receive(:bput).with('cast', anything).and_return('You gesture')
      allow(DRC).to receive(:bput).with('release mana', anything, anything)
      expect(DRC).to receive(:bput).with('release symbiosis', { 'no_resend' => true }, *DRCA::RELEASE_SYMBIOSIS_REPLIES).once
      DRCA.cast?('cast', true)
    end
  end

  # ----------------------------------------------
  # No-match timeout: DRC.bput returns '' when none of its patterns arrive
  # within its timeout (pinned in common_spec). These examples pin what
  # prepare? and cast? do with that value, as their docs describe.
  # ----------------------------------------------
  describe 'when DRC.bput times out with no match' do
    let(:sent) { [] }

    # Every bput times out unless the example overrides a command's reply.
    def silent_game(sent, replies = {})
      allow(DRC).to receive(:bput) do |cmd, *_patterns|
        sent << cmd
        reply = replies.fetch(cmd, '')
        reply.respond_to?(:call) ? reply.call : reply
      end
    end

    describe '.prepare?' do
      it "returns '' (truthy), not false" do
        silent_game(sent)
        result = DRCA.prepare?('fireball', 10)
        expect(result).to eq('')
        expect(result).to be_truthy
        expect(sent).to eq(['prepare fireball 10'])
      end

      it 'keeps a prepared symbiosis instead of releasing it' do
        silent_game(sent, 'prepare symbiosis' => 'You recall the exact details of the')
        expect(DRCA.prepare?('fireball', 10, true)).to eq('')
        expect(sent).to eq(['prepare symbiosis', 'prepare fireball 10'])
      end

      it 'still sends target for a tattoo TM prep' do
        silent_game(sent)
        expect(DRCA.prepare?('fireball', 10, false, 'prepare', true)).to eq('')
        expect(sent).to eq(['prepare fireball 10', 'target'])
      end

      it 'does not dispose of a runestone whose invoke timed out' do
        allow(DRCA).to receive(:get_settings).and_return(OpenStruct.new)
        expect(DRCI).not_to receive(:dispose_trash)
        silent_game(sent)
        expect(DRCA.prepare?('fireball', 10, false, 'prepare', false, 'rune')).to eq('')
        expect(sent).to eq(['prepare my rune'])
      end

      it "returns '' when the retry after a slipped offensive prep times out" do
        silent_game(sent)
        replies = ['Your desire to prepare this offensive spell suddenly slips away', '']
        allow(DRC).to receive(:bput).with('prepare fireball 10', anything) do |cmd, *_|
          sent << cmd
          replies.shift
        end
        expect(DRCA.prepare?('fireball', 10)).to eq('')
        expect(sent).to eq(['prepare fireball 10', 'prepare fireball 10'])
      end

      # Like '', a matched reply that has no failure arm passes through as is,
      # including a prep_messages entry that reads like a failure.
      ['You begin to draw your focus on', 'You seem to have forgotten this spell'].each do |prep_reply|
        it "returns the matched prep reply #{prep_reply.inspect} unchanged, keeping symbiosis" do
          replies = { 'prepare symbiosis' => 'You recall the exact details of the', 'prepare fireball 10' => prep_reply }
          silent_game(sent, replies)
          expect(DRCA.prepare?('fireball', 10, true)).to eq(prep_reply)
          expect(sent).to eq(['prepare symbiosis', 'prepare fireball 10'])
        end
      end
    end

    describe '.cast?' do
      it 'returns true and releases nothing when no failure flag was set' do
        silent_game(sent)
        expect(DRCA.cast?).to be true
        expect(sent).to eq(['cast'])
        expect(DRCA.backfired?).to be false
      end

      it 'keeps a symbiosis when no failure flag was set' do
        silent_game(sent)
        expect(DRCA.cast?('cast', true)).to be true
        expect(sent).to eq(['cast'])
      end

      it 'returns false and releases mana when a spell-fail line was seen while bput waited' do
        silent_game(sent, 'cast' => -> { Flags['spell-fail'] = ['Something is interfering with the spell']; '' })
        expect(DRCA.cast?).to be false
        expect(sent).to eq(['cast', 'release mana'])
      end

      it 'returns false and releases mana and symbiosis when a spell-fail line was seen with a symbiosis' do
        silent_game(sent, 'cast' => -> { Flags['spell-fail'] = ['Something is interfering with the spell']; '' })
        expect(DRCA.cast?('cast', true)).to be false
        expect(sent).to eq(['cast', 'release mana', 'release symbiosis'])
      end

      # spell-fail is read after the roundtime wait and the after actions, so
      # a failure line that only arrives then still counts.
      it 'returns false and releases mana when a spell-fail line arrives during the roundtime wait' do
        silent_game(sent)
        allow(DRCA).to receive(:waitrt?) { Flags['spell-fail'] = ['Your target pattern dissipates because'] }
        expect(DRCA.cast?).to be false
        expect(sent).to eq(['cast', 'release mana'])
      end

      it 'returns false and releases mana when a spell-fail line arrives during an after action' do
        silent_game(sent, 'invoke circle' => -> { Flags['spell-fail'] = ['Something is interfering with the spell']; '' })
        after = [{ 'message' => 'invoke circle', 'matches' => ['You invoke'] }]
        expect(DRCA.cast?('cast', false, [], after)).to be false
        expect(sent).to eq(['cast', 'invoke circle', 'release mana'])
      end

      it 'records a backfire seen while bput waited' do
        silent_game(sent, 'cast' => lambda {
          Flags['spell-fail'] = ['Your spell backfires']
          Flags['spell-backfired'] = ['Your spell backfires']
          ''
        })
        expect(DRCA.cast?).to be false
        expect(DRCA.backfired?).to be_truthy
      end

      it 'still retries when a cyclic-too-recent line was seen while bput waited' do
        replies = [-> { Flags['cyclic-too-recent'] = ['The mental strain of initiating a cyclic spell'] }, -> {}]
        silent_game(sent, 'cast' => -> { replies.shift.call; '' })
        expect(DRCA.cast?).to be true
        expect(sent).to eq(%w[cast cast])
      end

      it 'returns true when a barrage times out without a barrage failure' do
        silent_game(sent)
        expect(DRCA.cast?('barrage goblin')).to be true
        expect(sent).to eq(['barrage goblin'])
      end
    end

    describe '.cast_spell?' do
      let(:settings) do
        OpenStruct.new(
          cambrinth_items: [{ 'name' => nil }],
          cambrinth: 'armband',
          cambrinth_cap: 50,
          stored_cambrinth: false,
          use_harness_when_arcana_locked: false,
          dedicated_camb_use: nil,
          cambrinth_invoke_exact_amount: nil
        )
      end

      # A prep that drew no recognised reply goes on only if the game shows a
      # spell being prepared (see prep_confirmed?).
      def cast_data(extra = {})
        { 'abbrev' => 'fb', 'mana' => 10, 'cambrinth' => [5], 'prep_time' => 0, 'before' => [], 'after' => [] }.merge(extra)
      end

      before do
        allow(DRCA).to receive(:pause)
        allow(DRCA).to receive(:find_charge_invoke_stow)
      end

      it 'stops after the prep and releases it, charging and casting nothing, when no spell shows as prepared' do
        allow(XMLData).to receive(:prepared_spell).and_return('None')
        silent_game(sent)
        expect(DRCA.cast_spell?(cast_data, settings)).to be false
        expect(DRCA).not_to have_received(:find_charge_invoke_stow)
        expect(sent).to eq(['release mana', 'prep fb 10', 'release spell'])
        expect(bold_messages).to include("DRCA: no prep reply was recognised for 'fb' and no spell is being prepared - not casting")
      end

      it 'harnesses nothing when no spell shows as prepared' do
        allow(XMLData).to receive(:prepared_spell).and_return('None')
        allow(DRCA).to receive(:check_to_harness).and_return(true)
        expect(DRCA).not_to receive(:harness_mana)
        silent_game(sent)
        expect(DRCA.cast_spell(cast_data, settings)).to be_nil
      end

      it 'calls no post-prep, pre-cast or post-cast lifecycle hook when no spell shows as prepared' do
        allow(XMLData).to receive(:prepared_spell).and_return('None')
        stages = []
        silent_game(sent)
        DRCA.cast_spell(cast_data, settings, false, ->(stage, _data, _settings) { stages << stage })
        expect(stages).to eq(['pre-prep'])
      end

      # An `until DRCA.cast_spell?(...)` retry loop still stops after one
      # attempt when the prep went through with an unlisted reply and the
      # cast then went unanswered.
      it 'charges and casts once, reporting success, when a spell shows as prepared' do
        allow(XMLData).to receive(:prepared_spell).and_return('None', 'Fire Ball')
        silent_game(sent)
        expect(DRCA.cast_spell?(cast_data, settings)).to be true
        expect(DRCA).to have_received(:find_charge_invoke_stow).once
        expect(sent.count('prep fb 10')).to eq(1)
        expect(sent.count('cast')).to eq(1)
        expect(bold_messages).to be_empty
      end

      # An invoke is not checked against the indicator (see prep_confirmed?).
      it 'puts the runestone away, then charges and casts as before, when its invoke drew no reply and no spell shows as prepared' do
        allow(XMLData).to receive(:prepared_spell).and_return('None')
        allow(DRCA).to receive(:get_settings).and_return(OpenStruct.new)
        allow(DRCA).to receive(:prepare_to_cast_runestone?).and_return(true)
        allow(DRCI).to receive(:in_hands?).with('rune').and_return(true)
        expect(DRCI).to receive(:put_away_item?).with('rune', 'pack')
        settings.runestone_storage = 'pack'
        silent_game(sent)
        expect(DRCA.cast_spell?(cast_data('runestone_name' => 'rune', 'prep' => 'invoke'), settings)).to be true
        expect(DRCA).to have_received(:find_charge_invoke_stow).once
        expect(sent).to eq(['release mana', 'invoke my rune', 'cast'])
        expect(bold_messages).to be_empty
      end

      it 'charges and casts as before when a tattoo invoke drew no reply and no spell shows as prepared' do
        allow(XMLData).to receive(:prepared_spell).and_return('None')
        silent_game(sent)
        expect(DRCA.cast_spell?(cast_data('abbrev' => 'my tattoo', 'prep' => 'invoke'), settings)).to be true
        expect(DRCA).to have_received(:find_charge_invoke_stow).once
        expect(sent).to eq(['release mana', 'invoke my tattoo 10', 'cast'])
        expect(bold_messages).to be_empty
      end

      # The runestone alone exempts the prep: with no 'prep' key the command
      # is the default 'prep', which would otherwise get the indicator check.
      it 'charges and casts as before when a runestone prep with the default command drew no reply and no spell shows as prepared' do
        allow(XMLData).to receive(:prepared_spell).and_return('None')
        allow(DRCA).to receive(:get_settings).and_return(OpenStruct.new)
        allow(DRCA).to receive(:prepare_to_cast_runestone?).and_return(true)
        allow(DRCI).to receive(:in_hands?).with('rune').and_return(false)
        silent_game(sent)
        expect(DRCA.cast_spell?(cast_data('runestone_name' => 'rune'), settings)).to be true
        expect(DRCA).to have_received(:find_charge_invoke_stow).once
        expect(sent).to eq(['release mana', 'prep my rune', 'cast'])
        expect(bold_messages).to be_empty
      end

      # cast?'s spell-fail branch used to send release symbiosis after the
      # cast drew "You don't have a spell prepared!"; cast? is no longer run.
      it 'sends release spell but no release symbiosis when no spell shows as prepared' do
        allow(XMLData).to receive(:prepared_spell).and_return('None')
        silent_game(sent, 'prepare symbiosis' => 'You recall the exact details of the')
        expect(DRCA.cast_spell?(cast_data('symbiosis' => true), settings)).to be false
        expect(sent).to eq(['release mana', 'prepare symbiosis', 'prep fb 10', 'release spell'])
      end
    end

    describe '.ritual' do
      let(:settings) { OpenStruct.new(ignored_npcs: [], custom_spell_prep: nil) }
      let(:data) { { 'abbrev' => 'fb', 'mana' => 10, 'skip_retreat' => true, 'focus' => 'totem', 'cast' => 'cast', 'before' => [], 'after' => [] } }

      before do
        allow(DRCA).to receive(:pause)
        allow(DRCA).to receive(:checkprep).and_return('None')
      end

      it 'releases a spell left prepared before it preps, then preps and casts' do
        allow(DRCA).to receive(:checkprep).and_return('Fire Ball')
        allow(XMLData).to receive(:prepared_spell).and_return('Fire Ball')
        allow(DRCA).to receive(:find_focus)
        allow(DRCA).to receive(:invoke)
        allow(DRCA).to receive(:stow_focus)
        silent_game(sent)
        DRCA.ritual(data, settings)
        expect(sent).to eq(['release spell', 'prepare fb 10', 'cast'])
      end

      it 'sends no release before the prep when no spell is left prepared' do
        allow(XMLData).to receive(:prepared_spell).and_return('Fire Ball')
        allow(DRCA).to receive(:find_focus)
        allow(DRCA).to receive(:invoke)
        allow(DRCA).to receive(:stow_focus)
        silent_game(sent)
        DRCA.ritual(data, settings)
        expect(sent.first).to eq('prepare fb 10')
        expect(sent).not_to include('release spell')
      end

      it 'stops after the prep and releases it, without touching the focus or casting, when no spell shows as prepared' do
        allow(XMLData).to receive(:prepared_spell).and_return('None')
        expect(DRCA).not_to receive(:find_focus)
        expect(DRCA).not_to receive(:invoke)
        expect(DRCA).not_to receive(:stow_focus)
        silent_game(sent)
        expect(DRCA.ritual(data, settings)).to be_nil
        expect(sent).to eq(['prepare fb 10', 'release spell'])
        expect(bold_messages).to include("DRCA: no prep reply was recognised for 'fb' and no spell is being prepared - not casting")
      end

      it 'carries on to the focus invoke and the cast when a spell shows as prepared' do
        allow(XMLData).to receive(:prepared_spell).and_return('Fire Ball')
        expect(DRCA).to receive(:find_focus).with('totem', nil, nil, nil).ordered
        expect(DRCA).to receive(:invoke).with('totem', nil, nil).ordered
        expect(DRCA).to receive(:stow_focus).with('totem', nil, nil, nil).ordered
        silent_game(sent)
        DRCA.ritual(data, settings)
        expect(sent).to eq(['prepare fb 10', 'cast'])
      end

      # An invoke is not checked against the indicator (see prep_confirmed?).
      it 'carries on to the focus invoke and the cast when an invoke drew no reply and no spell shows as prepared' do
        allow(XMLData).to receive(:prepared_spell).and_return('None')
        expect(DRCA).to receive(:find_focus).with('totem', nil, nil, nil).ordered
        expect(DRCA).to receive(:invoke).with('totem', nil, nil).ordered
        expect(DRCA).to receive(:stow_focus).with('totem', nil, nil, nil).ordered
        silent_game(sent)
        DRCA.ritual(data.merge('prep' => 'invoke'), settings)
        expect(sent).to eq(['invoke fb 10', 'cast'])
        expect(bold_messages).to be_empty
      end
    end

    describe '.crafting_prepare_spell' do
      it "returns prepare?'s '' unchanged" do
        allow(DRCMM).to receive(:set_moon_data).and_return(true)
        allow(DRCA).to receive(:checkprep).and_return('None')
        settings = OpenStruct.new(custom_spell_prep: nil)
        silent_game(sent)
        expect(DRCA.crafting_prepare_spell({ 'abbrev' => 'fb', 'mana' => 10 }, settings)).to eq('')
        expect(sent).to eq(['release mana', 'prep fb 10'])
      end
    end

    describe '.crafting_cast_spell' do
      it "returns cast?'s true for a cast that timed out with no failure flag" do
        allow(DRCA).to receive(:normalize_cambrinth_items)
        allow(DRCA).to receive(:check_to_harness).and_return(false)
        expect(DRCA).to receive(:charge_cambrinth_items)
        silent_game(sent)
        data = { 'cast' => 'cast', 'cambrinth' => [5], 'before' => [], 'after' => [] }
        expect(DRCA.crafting_cast_spell(data, OpenStruct.new(use_harness_when_arcana_locked: false))).to be true
        expect(sent).to eq(['cast'])
      end
    end
  end

  # ----------------------------------------------
  # backfired?
  # ----------------------------------------------
  describe '.backfired?' do
    it 'returns false by default' do
      expect(DRCA.backfired?).to be false
    end
  end

  # ----------------------------------------------
  # find_focus
  # ----------------------------------------------
  describe '.find_focus' do
    it 'returns nil when focus is nil' do
      expect(DRCA.find_focus(nil, false, nil, false)).to be_nil
    end

    it 'calls DRCI.remove_item? for worn focus' do
      expect(DRCI).to receive(:remove_item?).with('orb').and_return(true)
      expect(DRCA.find_focus('orb', true, nil, false)).to be true
    end

    it 'calls DRCI.untie_item? for tied focus' do
      expect(DRCI).to receive(:untie_item?).with('orb', 'belt').and_return(true)
      expect(DRCA.find_focus('orb', false, 'belt', false)).to be true
    end

    it 'uses wield bput for sheathed focus' do
      allow(DRC).to receive(:bput).with(/wield my orb/, anything, anything).and_return('You draw out')
      expect(DRCA.find_focus('orb', false, nil, true)).to be true
    end

    it 'returns false on wield failure' do
      allow(DRC).to receive(:bput).with(/wield my orb/, anything, anything).and_return('Wield what')
      expect(DRCA.find_focus('orb', false, nil, true)).to be false
    end

    it 'calls DRCI.get_item? for stowed focus' do
      expect(DRCI).to receive(:get_item?).with('orb').and_return(true)
      expect(DRCA.find_focus('orb', false, nil, false)).to be true
    end
  end

  # ----------------------------------------------
  # stow_focus
  # ----------------------------------------------
  describe '.stow_focus' do
    it 'returns nil when focus is nil' do
      expect(DRCA.stow_focus(nil, false, nil, false)).to be_nil
    end

    it 'calls DRCI.wear_item? for worn focus' do
      expect(DRCI).to receive(:wear_item?).with('orb').and_return(true)
      expect(DRCA.stow_focus('orb', true, nil, false)).to be true
    end

    it 'calls DRCI.tie_item? for tied focus' do
      expect(DRCI).to receive(:tie_item?).with('orb', 'belt').and_return(true)
      expect(DRCA.stow_focus('orb', false, 'belt', false)).to be true
    end

    it 'retries tie on failure and gives up at 0 retries' do
      expect(DRCI).to receive(:tie_item?).with('orb', 'belt').and_return(false)
      result = DRCA.stow_focus('orb', false, 'belt', false, retries: 0)
      expect(result).to be false
      expect(bold_messages.any? { |m| m.include?('stow_focus exhausted') }).to be true
    end

    it 'uses sheathe bput for sheathed focus' do
      allow(DRC).to receive(:bput).with(/sheathe my orb/, anything, anything).and_return('You sheathe')
      expect(DRCA.stow_focus('orb', false, nil, true)).to be true
    end

    it 'returns false on sheathe failure' do
      allow(DRC).to receive(:bput).with(/sheathe my orb/, anything, anything).and_return("Sheathe your sword where")
      expect(DRCA.stow_focus('orb', false, nil, true)).to be false
    end

    it 'calls DRCI.stow_item? for stowed focus' do
      expect(DRCI).to receive(:stow_item?).with('orb').and_return(true)
      expect(DRCA.stow_focus('orb', false, nil, false)).to be true
    end
  end

  # ----------------------------------------------
  # find_cambrinth / stow_cambrinth / skilled_to_charge_while_worn?
  # ----------------------------------------------
  describe '.find_cambrinth' do
    it 'gets stored cambrinth from stow or tries remove' do
      expect(DRCI).to receive(:get_item_if_not_held?).with('armband').and_return(true)
      DRCA.find_cambrinth('armband', true, 50)
    end

    it 'checks hands then removes then gets for non-skilled worn' do
      allow(DRSkill).to receive(:getrank).with('Arcana').and_return(0)
      expect(DRCI).to receive(:in_hands?).with('armband').and_return(true)
      DRCA.find_cambrinth('armband', false, 50)
    end

    it 'returns true when skilled to charge while worn' do
      allow(DRSkill).to receive(:getrank).with('Arcana').and_return(999)
      expect(DRCA.find_cambrinth('armband', false, 50)).to be true
    end
  end

  describe '.stow_cambrinth' do
    it 'stows stored cambrinth' do
      allow(DRCI).to receive(:get_item_if_not_held?).and_return(true)
      expect(DRCI).to receive(:stow_item?).with('armband').and_return(true)
      DRCA.stow_cambrinth('armband', true, 50)
    end

    it 'wears cambrinth if in hands' do
      allow(DRCI).to receive(:in_hands?).with('armband').and_return(true)
      expect(DRCI).to receive(:wear_item?).with('armband').and_return(true)
      DRCA.stow_cambrinth('armband', false, 50)
    end

    it 'returns true if not in hands and not stored' do
      allow(DRCI).to receive(:in_hands?).with('armband').and_return(false)
      expect(DRCA.stow_cambrinth('armband', false, 50)).to be true
    end
  end

  describe '.skilled_to_charge_while_worn?' do
    it 'returns true when arcana rank is sufficient' do
      allow(DRSkill).to receive(:getrank).with('Arcana').and_return(300)
      expect(DRCA.skilled_to_charge_while_worn?(50)).to be true
    end

    it 'returns false when arcana rank is insufficient' do
      allow(DRSkill).to receive(:getrank).with('Arcana').and_return(100)
      expect(DRCA.skilled_to_charge_while_worn?(50)).to be false
    end
  end

  # ----------------------------------------------
  # charge_and_invoke
  # ----------------------------------------------
  describe '.charge_and_invoke' do
    it 'returns early for nil charges' do
      expect(DRCA).not_to receive(:charge?)
      DRCA.charge_and_invoke('armband', nil, nil)
    end

    it 'returns early for empty charges' do
      expect(DRCA).not_to receive(:charge?)
      DRCA.charge_and_invoke('armband', nil, [])
    end

    it 'charges and invokes with exact amount' do
      allow(DRCA).to receive(:charge?).and_return(true)
      expect(DRCA).to receive(:invoke).with('armband', nil, 30)
      DRCA.charge_and_invoke('armband', nil, [10, 20], true)
    end

    it 'invokes without amount when invoke_exact_amount is nil' do
      allow(DRCA).to receive(:charge?).and_return(true)
      expect(DRCA).to receive(:invoke).with('armband', nil, nil)
      DRCA.charge_and_invoke('armband', nil, [10, 20], nil)
    end

    it 'stops charging on first charge failure' do
      charge_count = 0
      allow(DRCA).to receive(:charge?) do
        charge_count += 1
        charge_count == 1
      end
      allow(DRCA).to receive(:invoke)
      DRCA.charge_and_invoke('armband', nil, [10, 20, 30], nil)
      expect(charge_count).to eq(2)
    end
  end

  # ----------------------------------------------
  # invoke
  # ----------------------------------------------
  describe '.invoke' do
    it 'returns early for nil cambrinth' do
      expect(DRC).not_to receive(:bput)
      DRCA.invoke(nil, nil, nil)
    end

    it 'invokes successfully' do
      allow(DRC).to receive(:bput).and_return('Your cambrinth absorbs')
      DRCA.invoke('armband', nil, 10)
    end

    it 'warns and retries on clumsy error when not in hands' do
      allow(DRC).to receive(:bput).and_return('you find it too clumsy', 'Your cambrinth absorbs')
      allow(DRCI).to receive(:in_hands?).with('armband').and_return(false, true)
      allow(DRCA).to receive(:find_cambrinth)
      allow(DRCA).to receive(:stow_cambrinth)
      DRCA.invoke('armband', nil, 10)
      expect(bold_messages.any? { |m| m.include?('arcana skill is too low to invoke') }).to be true
    end
  end

  # ----------------------------------------------
  # charge?
  # ----------------------------------------------
  describe '.charge?' do
    it 'returns truthy on success' do
      allow(DRC).to receive(:bput).and_return('Your cambrinth absorbs all of the energy')
      expect(DRCA.charge?('armband', 10)).to be_truthy
    end

    it 'tries harness on no condition' do
      allow(DRC).to receive(:bput).with(/charge my armband/, anything, anything).and_return('You are in no condition to do that')
      expect(DRCA).to receive(:harness?).with(10).and_return(true)
      expect(DRCA.charge?('armband', 10)).to be true
    end

    it 'warns on missing cambrinth' do
      allow(DRC).to receive(:bput).with(/charge my armband/, anything, anything).and_return("You'll have to hold it")
      allow(DRCI).to receive(:in_hands?).and_return(true)
      DRCA.charge?('armband', 10)
      expect(bold_messages.any? { |m| m.include?('where did your cambrinth go') }).to be true
    end
  end

  # ----------------------------------------------
  # release_cyclics
  # ----------------------------------------------
  describe '.release_cyclics' do
    it 'releases active cyclics' do
      spell_data = {
        'Fire Rain' => { 'cyclic' => true, 'abbrev' => 'fr' },
        'Fire Ball' => { 'cyclic' => false, 'abbrev' => 'fb' }
      }
      DRSpells.active_spells = { 'Fire Rain' => 300 }
      mock_data = double('data', spell_data: spell_data)
      allow(DRCA).to receive(:get_data).with('spells').and_return(mock_data)
      expect(DRC).to receive(:bput).with('release fr', DRCA::CYCLIC_RELEASE_SUCCESS_PATTERNS, 'Release what?')
      DRCA.release_cyclics
    end

    it 'skips spells in no-release list' do
      spell_data = { 'Fire Rain' => { 'cyclic' => true, 'abbrev' => 'fr' } }
      DRSpells.active_spells = { 'Fire Rain' => 300 }
      mock_data = double('data', spell_data: spell_data)
      allow(DRCA).to receive(:get_data).with('spells').and_return(mock_data)
      expect(DRC).not_to receive(:bput).with('release fr', anything, anything)
      DRCA.release_cyclics(['Fire Rain'])
    end
  end

  # ----------------------------------------------
  # prepare_to_cast_runestone? / get_runestone?
  # ----------------------------------------------
  describe '.prepare_to_cast_runestone?' do
    let(:settings) { OpenStruct.new(runestone_storage: 'pouch') }
    let(:spell) { { 'runestone_name' => 'moonstone' } }

    it 'returns true when runestone is available' do
      allow(DRCI).to receive(:inside?).and_return(true)
      allow(DRCI).to receive(:in_hands?).and_return(true)
      expect(DRCA.prepare_to_cast_runestone?(spell, settings)).to be true
    end

    it 'returns false with message when out of runestones' do
      allow(DRCI).to receive(:inside?).and_return(false)
      expect(DRCA.prepare_to_cast_runestone?(spell, settings)).to be false
      expect(bold_messages.any? { |m| m.include?('out of moonstone') }).to be true
    end
  end

  describe '.get_runestone?' do
    let(:settings) { OpenStruct.new(runestone_storage: 'pouch') }

    it 'returns true if already in hands' do
      allow(DRCI).to receive(:in_hands?).with('moonstone').and_return(true)
      expect(DRCA.get_runestone?('moonstone', settings)).to be true
    end

    it 'returns true on successful get' do
      allow(DRCI).to receive(:in_hands?).with('moonstone').and_return(false)
      allow(DRC).to receive(:bput).and_return('You get a moonstone')
      expect(DRCA.get_runestone?('moonstone', settings)).to be true
    end

    it 'returns false and disposes useless runestone' do
      allow(DRCI).to receive(:in_hands?).with('moonstone').and_return(false)
      allow(DRC).to receive(:bput).and_return('You get a useless moonstone')
      expect(DRCI).to receive(:dispose_trash).with('moonstone')
      expect(DRCA.get_runestone?('moonstone', settings)).to be false
      expect(bold_messages.any? { |m| m.include?('useless moonstone') }).to be true
    end

    it 'returns false when runestone not found' do
      allow(DRCI).to receive(:in_hands?).with('moonstone').and_return(false)
      allow(DRC).to receive(:bput).and_return('What were you referring to')
      expect(DRCA.get_runestone?('moonstone', settings)).to be false
      expect(bold_messages.any? { |m| m.include?('could not find moonstone') }).to be true
    end
  end

  # ----------------------------------------------
  # cast_spell? / cast_spell
  # ----------------------------------------------
  describe '.cast_spell?' do
    it 'returns true when cast_spell returns truthy' do
      allow(DRCA).to receive(:cast_spell).and_return('You gesture')
      expect(DRCA.cast_spell?({}, {})).to be true
    end

    it 'returns false when cast_spell returns nil' do
      allow(DRCA).to receive(:cast_spell).and_return(nil)
      expect(DRCA.cast_spell?(nil, {})).to be false
    end
  end

  describe '.cast_spell' do
    it 'returns nil for nil data' do
      expect(DRCA.cast_spell(nil, {})).to be_nil
    end

    it 'returns nil for nil settings' do
      expect(DRCA.cast_spell({}, nil)).to be_nil
    end

    # cast? is not reached on these paths, so cast_spell? reports false even
    # though the spell went off.
    it 'returns nil without casting after a successful segue, so cast_spell? returns false' do
      data = { 'abbrev' => 'ae', 'mana' => 10, 'prep' => 'segue' }
      allow(DRCA).to receive(:segue?).with('ae', 10).and_return(true)
      expect(DRCA).not_to receive(:cast?)
      expect(DRCA.cast_spell(data, OpenStruct.new)).to be_nil
      expect(DRCA.cast_spell?(data, OpenStruct.new)).to be false
    end

    it 'returns nil after running a ritual spell, so cast_spell? returns false' do
      data = { 'abbrev' => 'ae', 'mana' => 10, 'ritual' => true }
      allow(DRCA).to receive(:ritual)
      expect(DRCA.cast_spell(data, OpenStruct.new)).to be_nil
      expect(DRCA.cast_spell?(data, OpenStruct.new)).to be false
      expect(DRCA).to have_received(:ritual).twice
    end
  end

  # ----------------------------------------------
  # segue?
  # ----------------------------------------------
  describe '.segue?' do
    it 'returns true on successful segue' do
      allow(DRC).to receive(:bput).and_return('You segue')
      expect(DRCA.segue?('ae', 10)).to be true
    end

    it 'returns false when not performing cyclic' do
      allow(DRC).to receive(:bput).and_return('You must be performing a cyclic spell to segue from')
      expect(DRCA.segue?('ae', 10)).to be false
    end
  end

  # ----------------------------------------------
  # check_to_harness
  # ----------------------------------------------
  describe '.check_to_harness' do
    it 'returns false when should_harness is false' do
      expect(DRCA.check_to_harness(false)).to be false
    end

    it 'returns false when Attunement xp exceeds Arcana xp' do
      allow(DRSkill).to receive(:getxp).with('Attunement').and_return(30)
      allow(DRSkill).to receive(:getxp).with('Arcana').and_return(10)
      expect(DRCA.check_to_harness(true)).to be false
    end

    it 'returns true when Arcana xp >= Attunement xp' do
      allow(DRSkill).to receive(:getxp).with('Attunement').and_return(10)
      allow(DRSkill).to receive(:getxp).with('Arcana').and_return(30)
      expect(DRCA.check_to_harness(true)).to be true
    end
  end

  # ----------------------------------------------
  # normalize_cambrinth_items (private, tested via cast_spell)
  # ----------------------------------------------
  describe 'normalize_cambrinth_items (via cast_spell)' do
    it 'normalizes settings when cambrinth_items name is nil' do
      settings = OpenStruct.new(
        cambrinth_items: [{ 'name' => nil }],
        cambrinth: 'armband',
        cambrinth_cap: 50,
        stored_cambrinth: false,
        use_harness_when_arcana_locked: false,
        dedicated_camb_use: nil,
        cambrinth_invoke_exact_amount: nil,
        osrel_no_harness: true,
        osrel_amount: 0,
        waggle_spells_mana_threshold: 10,
        waggle_spells_concentration_threshold: 10
      )
      data = { 'abbrev' => 'fb', 'mana' => 10, 'cambrinth' => [5], 'prep_time' => 0 }
      allow(DRCA).to receive(:prepare?).and_return('You begin to')
      allow(DRCA).to receive(:cast?).and_return(true)
      allow(DRCA).to receive(:find_charge_invoke_stow)
      DRCA.cast_spell(data, settings)
      expect(settings.cambrinth_items[0]['name']).to eq('armband')
    end
  end

  # ----------------------------------------------
  # choose_avtalia
  # ----------------------------------------------
  describe '.choose_avtalia' do
    it 'returns nil when no cambrinth matches' do
      allow(UserVars).to receive(:avtalia).and_return({})
      expect(DRCA.choose_avtalia(10, 50)).to be_nil
    end
  end

  # ----------------------------------------------
  # check_elemental_charge
  # ----------------------------------------------
  describe '.check_elemental_charge' do
    it 'returns 0 for non-warrior-mages' do
      DRStats.guild = 'Bard'
      expect(DRCA.check_elemental_charge).to eq(0)
    end

    it 'returns correct charge level for warrior mage' do
      DRStats.guild = 'Warrior Mage'
      allow(DRC).to receive(:bput).and_return('A charge dances through your body.')
      expect(DRCA.check_elemental_charge).to eq(3)
    end
  end

  # ----------------------------------------------
  # perc_symbiotic_research / release_magical_research
  # ----------------------------------------------
  describe '.perc_symbiotic_research' do
    it 'returns symbiosis type when active' do
      allow(DRC).to receive(:bput).and_return('combine the weaves of the lunar symbiosis')
      expect(DRCA.perc_symbiotic_research).to eq('lunar')
    end

    it 'returns nil when no symbiosis active' do
      allow(DRC).to receive(:bput).and_return('Roundtime')
      expect(DRCA.perc_symbiotic_research).to be_nil
    end
  end

  # ----------------------------------------------
  # Symbiosis release. Game lines are verbatim from DragonRealms logs.
  # ----------------------------------------------
  describe 'symbiosis release' do
    let(:sent) { [] }
    let(:prompt_line) { "Are you sure you'd like to remove the Resolve symbiosis from your memory?  Repeat this command in 30 seconds to confirm." }
    let(:release_replies) do
      {
        released: 'You release the Resolve symbiosis.',
        none: "But you haven't prepared a symbiosis!",
        confirm_prompt: prompt_line,
        wiped: 'You intentionally wipe the Resolve symbiosis from your memory.'
      }
    end

    # The game: each command's reply line runs through DRSymbiosis (as
    # DRParser does), and bput returns the text its first matching pattern
    # matched, as DRC.bput does.
    def game(sent, replies)
      allow(DRC).to receive(:bput) do |cmd, *patterns|
        sent << cmd
        patterns.shift if patterns.first.is_a?(Hash)
        line = replies.fetch(cmd, '')
        line = line.call if line.respond_to?(:call)
        Lich::DragonRealms::DRSymbiosis.observe(line) unless line.empty?
        match = patterns.flatten.lazy.map { |pat| pat.is_a?(Regexp) ? line.match(pat) : (line.include?(pat) ? [pat] : nil) }.find(&:itself)
        match ? match.to_a.first : ''
      end
    end

    describe 'RELEASE_SYMBIOSIS_REPLIES' do
      it 'matches every logged reply to release symbiosis' do
        release_replies.each_value do |line|
          expect(DRCA::RELEASE_SYMBIOSIS_REPLIES.any? { |pat| pat.match?(line) }).to be(true), line
        end
      end

      it 'does not match a DRC echo of the forget prompt' do
        echo = "DRC: > #{prompt_line}"
        expect(DRCA::RELEASE_SYMBIOSIS_REPLIES.none? { |pat| pat.match?(echo) }).to be true
      end
    end

    describe '.release_symbiosis' do
      it 'sends nothing when no symbiosis is prepared' do
        Lich::DragonRealms::DRSymbiosis.prepared = false
        game(sent, {})
        expect(DRCA.release_symbiosis).to eq(:not_prepared)
        expect(sent).to be_empty
      end

      it 'sends nothing within the window after a forget prompt from any sender, even with a symbiosis prepared since' do
        Lich::DragonRealms::DRSymbiosis.observe(prompt_line)
        Lich::DragonRealms::DRSymbiosis.prepared = true
        game(sent, {})
        expect(DRCA.release_symbiosis).to eq(:wipe_armed)
        expect(sent).to be_empty
      end

      it 'sends once after the window has passed' do
        Lich::DragonRealms::DRSymbiosis.observe(prompt_line, Time.now - Lich::DragonRealms::DRSymbiosis::WIPE_CONFIRM_WINDOW - 1)
        Lich::DragonRealms::DRSymbiosis.prepared = true
        game(sent, 'release symbiosis' => release_replies[:released])
        expect(DRCA.release_symbiosis).to eq(:released)
        expect(sent).to eq(['release symbiosis'])
      end

      it 'releases a prepared symbiosis' do
        Lich::DragonRealms::DRSymbiosis.prepared = true
        game(sent, 'release symbiosis' => release_replies[:released])
        expect(DRCA.release_symbiosis).to eq(:released)
        expect(Lich::DragonRealms::DRSymbiosis.prepared).to be false
      end

      # Unknown state (a new session): one send, and every reply is
      # recognised rather than waited out.
      { released: :released, none: :none, confirm_prompt: :confirm_prompt, wiped: :wiped }.each do |reply, outcome|
        it "sends once when the state is unknown and returns #{outcome.inspect} for its reply" do
          game(sent, 'release symbiosis' => release_replies[reply])
          expect(DRCA.release_symbiosis).to eq(outcome)
          expect(sent).to eq(['release symbiosis'])
        end
      end

      # Another script's release draws the forget prompt, or its cast uses the
      # symbiosis, while this call waits out roundtime. The state is read
      # after the wait, so the stale reading taken before it sends nothing.
      it 'reads the state after the roundtime wait: sends nothing when a forget prompt arrived during it' do
        allow(DRCA).to receive(:waitrt?) { Lich::DragonRealms::DRSymbiosis.observe(prompt_line) }
        game(sent, 'release symbiosis' => release_replies[:wiped])
        expect(DRCA.release_symbiosis).to eq(:wipe_armed)
        expect(sent).to be_empty
      end

      it 'reads the state after the roundtime wait: sends nothing when a cast used the symbiosis during it' do
        Lich::DragonRealms::DRSymbiosis.prepared = true
        allow(DRCA).to receive(:waitrt?) do
          Lich::DragonRealms::DRSymbiosis.observe('Familiar streams of magic blend with the weave of your Rage of the Clans spell and you feel your discipline increase.')
        end
        game(sent, 'release symbiosis' => prompt_line)
        expect(DRCA.release_symbiosis).to eq(:not_prepared)
        expect(sent).to be_empty
      end

      it 'returns :no_reply when nothing listed arrives' do
        game(sent, {})
        expect(DRCA.release_symbiosis).to eq(:no_reply)
      end

      # DragonRealms logs: a crafting script sent release symbiosis after two
      # items 30 seconds apart; the second confirmed the prompt and wiped the
      # research. Through release_symbiosis the second call sends nothing.
      it 'never sends the confirming second release after a forget prompt' do
        game(sent, 'release symbiosis' => -> { sent.count('release symbiosis') > 1 ? release_replies[:wiped] : prompt_line })
        expect(DRCA.release_symbiosis).to eq(:confirm_prompt)
        expect(DRCA.release_symbiosis).to eq(:wipe_armed)
        expect(sent).to eq(['release symbiosis'])
      end
    end

    describe '.cast? on a failed cast with a symbiosis' do
      # DragonRealms logs: the trainer prepared a symbiosis, another script
      # cast it away, and the trainer's cast drew "You don't have a spell
      # prepared!" (a spell-fail line).
      it 'releases mana but sends no release symbiosis once another cast used the symbiosis' do
        Lich::DragonRealms::DRSymbiosis.observe('You recall the exact details of the Resolve symbiosis, preparing to integrate it with the next spell you cast.')
        Lich::DragonRealms::DRSymbiosis.observe('Familiar streams of magic blend with the weave of your Rage of the Clans spell and you feel your discipline increase.')
        game(sent, 'cast' => -> { Flags['spell-fail'] = ["You don't have a spell prepared!"]; "You don't have a spell prepared!" })
        expect(DRCA.cast?('cast', true)).to be false
        expect(sent).to eq(['cast', 'release mana'])
      end

      it 'releases a symbiosis that is still prepared' do
        Lich::DragonRealms::DRSymbiosis.prepared = true
        game(sent, 'cast'              => -> { Flags['spell-fail'] = ['Something is interfering with the spell']; 'Something is interfering with the spell' },
                   'release symbiosis' => release_replies[:released])
        expect(DRCA.cast?('cast', true)).to be false
        expect(sent).to eq(['cast', 'release mana', 'release symbiosis'])
      end
    end

    describe '.prepare? on a failed prep with a symbiosis' do
      it 'sends no release symbiosis when the symbiosis prep was refused too' do
        game(sent, 'prepare symbiosis'   => "But you haven't prepared a symbiosis!",
                   'prepare fireball 10' => 'Something in the area interferes with your spell preparations')
        expect(DRCA.prepare?('fireball', 10, true)).to be false
        expect(sent).to eq(['prepare symbiosis', 'prepare fireball 10'])
      end

      it 'releases the symbiosis it prepared' do
        game(sent, 'prepare symbiosis'   => 'You recall the exact details of the Resolve symbiosis, preparing to integrate it with the next spell you cast.',
                   'prepare fireball 10' => 'Something in the area interferes with your spell preparations',
                   'release symbiosis'   => release_replies[:released])
        expect(DRCA.prepare?('fireball', 10, true)).to be false
        expect(sent).to eq(['prepare symbiosis', 'prepare fireball 10', 'release symbiosis'])
      end

      it 'does not wipe the research when two failed preps follow each other' do
        game(sent, 'prepare symbiosis'   => '',
                   'prepare fireball 10' => 'Something in the area interferes with your spell preparations',
                   'release symbiosis'   => -> { sent.count('release symbiosis') > 1 ? release_replies[:wiped] : prompt_line })
        2.times { expect(DRCA.prepare?('fireball', 10, true)).to be false }
        expect(sent.count('release symbiosis')).to eq(1)
      end
    end

    describe '.release_magical_research' do
      it 'still sends both commands, whatever the tracked state' do
        Lich::DragonRealms::DRSymbiosis.prepared = false
        Lich::DragonRealms::DRSymbiosis.observe(prompt_line)
        game(sent, 'release symbiosis' => -> { sent.count('release symbiosis') > 1 ? release_replies[:wiped] : prompt_line })
        DRCA.release_magical_research
        expect(sent).to eq(['release symbiosis', 'release symbiosis'])
      end
    end
  end

  describe '.release_magical_research' do
    it 'sends release symbiosis twice' do
      expect(DRC).to receive(:bput).with('release symbiosis', anything, anything, anything).twice
      DRCA.release_magical_research
    end
  end

  # ----------------------------------------------
  # perc_mana
  # ----------------------------------------------
  describe '.perc_mana' do
    it 'returns nil for barbarians' do
      DRStats.guild = 'Barbarian'
      expect(DRCA.perc_mana).to be_nil
    end

    it 'returns nil for thieves' do
      DRStats.guild = 'Thief'
      expect(DRCA.perc_mana).to be_nil
    end

    # Real PERC MANA reply lines for a Moon Mage: one line per Lunar spellbook,
    # then Roundtime. The (N/M) figure is the level on the 21-step mana scale.
    let(:lunar_book_lines) do
      [
        'You reach out with your senses and see blinding (21/21) streams of cold, white Lunar mana available for the Fabrication book.',
        'You reach out with your senses and see glaring (19/21) streams of cold, white Lunar mana available for the Illusion book.',
        'You reach out with your senses and see blazing (20/21) streams of cold, white Lunar mana available for the Noematics book.'
      ]
    end

    context 'when a moon mage gets the three-book PERC MANA reply' do
      before { DRStats.guild = 'Moon Mage' }

      it 'returns the level of each Lunar book, keyed by book name' do
        allow(Lich::Util).to receive(:issue_command).and_return(lunar_book_lines + ['Roundtime: 3 sec.'])
        expect(DRCA.perc_mana).to eq('fabrication' => 21, 'illusion' => 19, 'noematics' => 20)
      end

      it 'does not depend on the order of the book lines' do
        allow(Lich::Util).to receive(:issue_command).and_return(lunar_book_lines.reverse + ['Roundtime: 3 sec.'])
        expect(DRCA.perc_mana).to eq('fabrication' => 21, 'illusion' => 19, 'noematics' => 20)
      end

      it 'tolerates leading and trailing whitespace on the captured lines' do
        allow(Lich::Util).to receive(:issue_command).and_return(lunar_book_lines.map { |l| "  #{l}  " } + ['Roundtime: 3 sec.'])
        expect(DRCA.perc_mana).to eq('fabrication' => 21, 'illusion' => 19, 'noematics' => 20)
      end

      it 'reads the level from the adjective when the (N/M) figure is absent' do
        lines = lunar_book_lines.map { |l| l.sub(%r{ \(\d+/\d+\)}, '') }
        allow(Lich::Util).to receive(:issue_command).and_return(lines + ['Roundtime: 3 sec.'])
        expect(DRCA.perc_mana).to eq('fabrication' => 21, 'illusion' => 19, 'noematics' => 20)
      end

      it 'skips a book whose adjective is unknown and has no (N/M) figure, and says so' do
        unknown = 'You reach out with your senses and see intense streams of cold, white Lunar mana available for the Illusion book.'
        allow(Lich::Util).to receive(:issue_command).and_return([lunar_book_lines[0], unknown, lunar_book_lines[2], 'Roundtime: 3 sec.'])
        expect(DRCA.perc_mana).to eq('fabrication' => 21, 'noematics' => 20)
        expect(bold_messages.any? { |m| m.include?("unknown mana level 'intense'") && m.include?('Illusion') }).to be true
      end

      it 'returns nil, with the message, when the only book line has an unknown adjective and no figure' do
        unknown = 'You reach out with your senses and see intense streams of cold, white Lunar mana available for the Illusion book.'
        allow(Lich::Util).to receive(:issue_command).and_return([unknown, 'Roundtime: 3 sec.'])
        expect(DRCA.perc_mana).to be_nil
        expect(bold_messages.any? { |m| m.include?("unknown mana level 'intense'") }).to be true
      end

      it 'still trusts the (N/M) figure when the adjective is unknown' do
        line = 'You reach out with your senses and see intense (7/21) streams of cold, white Lunar mana available for the Illusion book.'
        allow(Lich::Util).to receive(:issue_command).and_return([line, 'Roundtime: 3 sec.'])
        expect(DRCA.perc_mana).to eq('illusion' => 7)
        expect(bold_messages).to be_empty
      end

      it 'reads the lowest level' do
        line = 'You reach out with your senses and see faint (1/21) streams of cold, white Lunar mana available for the Illusion book.'
        allow(Lich::Util).to receive(:issue_command).and_return([line, 'Roundtime: 3 sec.'])
        expect(DRCA.perc_mana).to eq('illusion' => 1)
      end

      it 'turns a multi-word book name into a snake_case key' do
        line = 'You reach out with your senses and see faint (1/21) streams of cold, white Lunar mana available for the Psychic Projection book.'
        allow(Lich::Util).to receive(:issue_command).and_return([line, 'Roundtime: 3 sec.'])
        expect(DRCA.perc_mana).to eq('psychic_projection' => 1)
      end

      it 'ignores captured lines that are not book lines' do
        noise = 'A void-black umbral moth glides in, shadows seeming to warp as it passes.'
        allow(Lich::Util).to receive(:issue_command).and_return([lunar_book_lines[0], noise, *lunar_book_lines[1..], 'Roundtime: 3 sec.'])
        expect(DRCA.perc_mana).to eq('fabrication' => 21, 'illusion' => 19, 'noematics' => 20)
      end

      it 'ignores a player quoting a book line' do
        speech = 'Bob says, "You reach out with your senses and see faint (1/21) streams of cold, white Lunar mana available for the Illusion book."'
        allow(Lich::Util).to receive(:issue_command).and_return([*lunar_book_lines, speech, 'Roundtime: 3 sec.'])
        expect(DRCA.perc_mana).to eq('fabrication' => 21, 'illusion' => 19, 'noematics' => 20)
      end

      it 'returns nil when no captured line names a book' do
        line = 'You reach out with your senses and see blazing (20/21) streams of golden Holy mana radiating through the area.'
        allow(Lich::Util).to receive(:issue_command).and_return([line, 'Roundtime: 3 sec.'])
        expect(DRCA.perc_mana).to be_nil
      end

      it 'reads the level from the adjective when the figure is out of a maximum other than 21' do
        line = 'You reach out with your senses and see glaring (9/10) streams of cold, white Lunar mana available for the Illusion book.'
        allow(Lich::Util).to receive(:issue_command).and_return([line, 'Roundtime: 3 sec.'])
        expect(DRCA.perc_mana).to eq('illusion' => 19)
      end

      it 'skips a book whose figure is out of a maximum other than 21 and whose adjective is unknown' do
        line = 'You reach out with your senses and see intense (9/10) streams of cold, white Lunar mana available for the Illusion book.'
        allow(Lich::Util).to receive(:issue_command).and_return([line, 'Roundtime: 3 sec.'])
        expect(DRCA.perc_mana).to be_nil
        expect(bold_messages.any? { |m| m.include?("unknown mana level 'intense'") }).to be true
      end

      it 'takes the (N/M) figure over the adjective when they disagree' do
        line = 'You reach out with your senses and see blinding (5/21) streams of cold, white Lunar mana available for the Illusion book.'
        allow(Lich::Util).to receive(:issue_command).and_return([line, 'Roundtime: 3 sec.'])
        expect(DRCA.perc_mana).to eq('illusion' => 5)
      end
    end

    context 'when the moon mage reply ends on Roundtime or is cut off' do
      before do
        DRStats.guild = 'Moon Mage'
      end

      it 'asks issue_command for the Roundtime line so a cut-off reply can be told apart' do
        allow(Lich::Util).to receive(:issue_command).and_return([])
        DRCA.perc_mana
        expect(Lich::Util).to have_received(:issue_command).with(
          'perc mana', described_class::PERC_MANA_START_PATTERN, described_class::PERC_MANA_END_PATTERN,
          usexml: false, quiet: true, include_end: true, timeout: 5
        )
      end

      it 'prints no message on a complete reply' do
        allow(Lich::Util).to receive(:issue_command).and_return(lunar_book_lines + ['Roundtime: 3 sec.'])
        expect(Lich::Messaging).not_to receive(:msg)
        DRCA.perc_mana
      end

      it 'prints a cut-off message and still parses when every book line arrived' do
        allow(Lich::Util).to receive(:issue_command).and_return(lunar_book_lines)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'DRCA: PERC MANA output was cut off (timeout); the result may be incomplete.')
        expect(DRCA.perc_mana).to eq('fabrication' => 21, 'illusion' => 19, 'noematics' => 20)
      end

      it 'prints a cut-off message and returns only the books that arrived' do
        allow(Lich::Util).to receive(:issue_command).and_return(lunar_book_lines.first(1))
        expect(Lich::Messaging).to receive(:msg).with('bold', 'DRCA: PERC MANA output was cut off (timeout); the result may be incomplete.')
        expect(DRCA.perc_mana).to eq('fabrication' => 21)
      end
    end

    # Lich::Util.issue_command returns [] on a timeout; it never returns nil.
    it 'returns nil when issue_command times out for moon mage' do
      DRStats.guild = 'Moon Mage'
      allow(Lich::Util).to receive(:issue_command).and_return([])
      expect(DRCA.perc_mana).to be_nil
    end

    it 'prints a timeout message when issue_command returns [] for moon mage' do
      DRStats.guild = 'Moon Mage'
      allow(Lich::Util).to receive(:issue_command).and_return([])
      expect(Lich::Messaging).to receive(:msg).with('bold', 'DRCA: Failed to capture PERC MANA output (timeout).')
      DRCA.perc_mana
    end

    it 'treats nil from issue_command the same as a timeout for moon mage' do
      DRStats.guild = 'Moon Mage'
      allow(Lich::Util).to receive(:issue_command).and_return(nil)
      expect(Lich::Messaging).to receive(:msg).with('bold', /DRCA: Failed to capture PERC MANA output/)
      expect(DRCA.perc_mana).to be_nil
    end

    it 'returns parsed mana for non-moon-mage casters' do
      DRStats.guild = 'Warrior Mage'
      allow(DRC).to receive(:bput).and_return('You reach out with your senses and see developing')
      allow(DRCA).to receive(:parse_mana_message).and_return(5)
      expect(DRCA.perc_mana).to eq(5)
    end
  end

  # ----------------------------------------------
  # shatter_regalia?
  # ----------------------------------------------
  describe '.shatter_regalia?' do
    it 'returns false for non-traders' do
      DRStats.guild = 'Warrior Mage'
      expect(DRCA.shatter_regalia?).to be false
    end

    it 'returns false for empty regalia' do
      DRStats.guild = 'Trader'
      expect(DRCA.shatter_regalia?([])).to be false
    end

    it 'removes each regalia item' do
      DRStats.guild = 'Trader'
      expect(DRC).to receive(:bput).with(/remove my gauntlet/, anything, anything, anything)
      expect(DRCA.shatter_regalia?(['gauntlet'])).to be true
    end
  end

  # ----------------------------------------------
  # find_charge_invoke_stow
  # ----------------------------------------------
  describe '.find_charge_invoke_stow' do
    it 'returns early for nil charges' do
      expect(DRCA).not_to receive(:find_cambrinth)
      DRCA.find_charge_invoke_stow('armband', false, 50, nil, nil)
    end

    it 'calls find, charge_and_invoke, and stow in sequence' do
      expect(DRCA).to receive(:find_cambrinth).with('armband', false, 50).ordered
      expect(DRCA).to receive(:charge_and_invoke).with('armband', nil, [10], nil).ordered
      expect(DRCA).to receive(:stow_cambrinth).with('armband', false, 50).ordered
      DRCA.find_charge_invoke_stow('armband', false, 50, nil, [10])
    end
  end

  # ----------------------------------------------
  # Cambrinth charge distribution
  # ----------------------------------------------
  # A three item setup where the first two items are far too small to hold a
  # full charge. This is the shape that exposed the old distribution bugs.
  def three_cambrinth_items
    [
      { 'name' => 'cambrinth earcuff', 'cap' => 4, 'stored' => false },
      { 'name' => 'cambrinth anklet', 'cap' => 4, 'stored' => false },
      { 'name' => 'sea urchin', 'cap' => 48, 'stored' => true }
    ]
  end

  describe '.split_cambrinth_charges' do
    it 'returns no charges when there is no mana' do
      expect(DRCA.split_cambrinth_charges(0, 3)).to eq([])
    end

    it 'returns no charges when the charge count is zero' do
      expect(DRCA.split_cambrinth_charges(30, 0)).to eq([])
    end

    it 'puts the remainder in the first charge' do
      expect(DRCA.split_cambrinth_charges(53, 4)).to eq([14, 13, 13, 13])
    end

    it 'splits evenly when the mana divides exactly' do
      expect(DRCA.split_cambrinth_charges(36, 3)).to eq([12, 12, 12])
    end

    it 'uses a single charge when asked for one' do
      expect(DRCA.split_cambrinth_charges(40, 1)).to eq([40])
    end

    it 'never loses mana and never exceeds the charge count' do
      (1..40).each do |mana|
        (1..5).each do |count|
          charges = DRCA.split_cambrinth_charges(mana, count)
          expect(charges.sum).to eq(mana)
          expect(charges.length).to be <= count
        end
      end
    end
  end

  describe '.distribute_cambrinth_charges' do
    it 'fills each item up to its cap before it uses the next item' do
      expect(DRCA.distribute_cambrinth_charges([3, 3, 40], three_cambrinth_items))
        .to eq([[[3], [3], [40]], 0])
    end

    it 'skips an item that is too small for the next charge' do
      expect(DRCA.distribute_cambrinth_charges([14, 13, 13], three_cambrinth_items))
        .to eq([[[], [], [14, 13, 13]], 0])
    end

    it 'never charges an item past its cap' do
      distribution, = DRCA.distribute_cambrinth_charges([11, 11, 11], three_cambrinth_items)
      distribution.each_with_index do |charges, index|
        expect(charges.sum).to be <= three_cambrinth_items[index]['cap']
      end
    end

    it 'puts each charge in the first item with room for it' do
      expect(DRCA.distribute_cambrinth_charges([5, 4, 4], three_cambrinth_items))
        .to eq([[[4], [4], [5]], 0])
    end

    it 'reports mana that fits in no item' do
      expect(DRCA.distribute_cambrinth_charges([19, 19, 18], three_cambrinth_items))
        .to eq([[[], [], [19, 19]], 18])
    end

    it 'drops trailing empty entries so unused items are skipped' do
      expect(DRCA.distribute_cambrinth_charges([2], three_cambrinth_items))
        .to eq([[[2]], 0])
    end

    it 'reports everything as leftover when there are no items' do
      expect(DRCA.distribute_cambrinth_charges([5, 5], [])).to eq([[], 10])
    end

    it 'ignores zero and negative charge values' do
      expect(DRCA.distribute_cambrinth_charges([0, 3, -2], three_cambrinth_items))
        .to eq([[[3]], 0])
    end

    it 'treats an unset cap as no limit' do
      items = [{ 'name' => 'armband', 'cap' => nil, 'stored' => false }]
      expect(DRCA.distribute_cambrinth_charges([10, 10], items)).to eq([[[10, 10]], 0])
    end
  end

  # ----------------------------------------------
  # calculate_mana
  # ----------------------------------------------
  describe '.calculate_mana' do
    let(:settings) do
      OpenStruct.new(
        prep_scaling_factor: 0.8,
        cambrinth_num_charges: 3,
        cambrinth_items: three_cambrinth_items,
        cambrinth_distribute_charges: true
      )
    end

    it 'fills the small items before the large one' do
      discern_data = {}
      DRCA.calculate_mana(5, 12, discern_data, false, settings)
      expect(discern_data['mana']).to eq(5)
      expect(discern_data['cambrinth']).to eq([[4], [4]])
    end

    it 'uses every item when there is mana for all of them' do
      discern_data = {}
      DRCA.calculate_mana(20, 50, discern_data, false, settings)
      expect(discern_data['cambrinth']).to eq([[4], [4], [28]])
      discern_data['cambrinth'].each_with_index do |charges, index|
        expect(charges.sum).to be <= three_cambrinth_items[index]['cap']
      end
    end

    it 'moves mana that fits in no item into the prep instead of losing it' do
      discern_data = {}
      DRCA.calculate_mana(40, 80, discern_data, false, settings)
      total = (120 * 0.8).floor
      charged = discern_data['cambrinth'].flatten.sum
      expect(discern_data['mana'] + charged).to eq(total)
    end

    it 'never loses mana for any discern result' do
      (1..60).each do |min|
        discern_data = {}
        DRCA.calculate_mana(min, min * 2, discern_data, false, OpenStruct.new(
                                                                 prep_scaling_factor: 0.8,
                                                                 cambrinth_num_charges: 3,
                                                                 cambrinth_items: three_cambrinth_items,
                                                                 cambrinth_distribute_charges: true
                                                               ))
        charged = (discern_data['cambrinth'] || []).flatten.sum
        expect(discern_data['mana'] + charged).to eq(((min * 3) * 0.8).floor)
      end
    end

    it 'puts everything in the prep for a cyclic or ritual spell' do
      discern_data = {}
      DRCA.calculate_mana(20, 50, discern_data, true, settings)
      expect(discern_data['cambrinth']).to be_nil
      expect(discern_data['mana']).to eq((70 * 0.8).floor)
    end

    it 'skips cambrinth when the charge count is zero' do
      settings.cambrinth_num_charges = 0
      discern_data = {}
      DRCA.calculate_mana(20, 50, discern_data, false, settings)
      expect(discern_data['cambrinth']).to be_nil
      expect(discern_data['mana']).to eq((70 * 0.8).floor)
    end

    it 'keeps the configured items when the charge count is zero' do
      settings.cambrinth_num_charges = 0
      DRCA.calculate_mana(20, 50, {}, false, settings)
      expect(settings.cambrinth_items.length).to eq(3)
    end

    it 'records the cambrinth caps it calculated against' do
      discern_data = {}
      DRCA.calculate_mana(20, 50, discern_data, false, settings)
      expect(discern_data['cambrinth_caps']).to eq([4, 4, 48])
    end
  end

  # ----------------------------------------------
  # day/night rule shared by do_buffs and dr-scripts
  # ----------------------------------------------
  describe '.day_night_ok?' do
    let(:night) { { 'day' => false, 'night' => true } }
    let(:day) { { 'day' => true, 'night' => false } }

    after(:each) { UserVars.sun = nil }

    it 'allows a night spell at night' do
      UserVars.sun = night
      expect(DRCA.day_night_ok?({ 'night' => true })).to be(true)
    end

    it 'rejects a night spell by day' do
      UserVars.sun = day
      expect(DRCA.day_night_ok?({ 'night' => true })).to be(false)
    end

    it 'allows a day spell by day' do
      UserVars.sun = day
      expect(DRCA.day_night_ok?({ 'day' => true })).to be(true)
    end

    it 'rejects a day spell at night' do
      UserVars.sun = night
      expect(DRCA.day_night_ok?({ 'day' => true })).to be(false)
    end

    it 'allows an unrestricted spell by day and at night' do
      UserVars.sun = day
      expect(DRCA.day_night_ok?({ 'abbrev' => 'bless' })).to be(true)
      UserVars.sun = night
      expect(DRCA.day_night_ok?({ 'abbrev' => 'bless' })).to be(true)
    end

    it 'treats night: false and day: false in yaml as unrestricted' do
      UserVars.sun = day
      expect(DRCA.day_night_ok?({ 'night' => false })).to be(true)
      UserVars.sun = night
      expect(DRCA.day_night_ok?({ 'day' => false })).to be(true)
    end

    it 'rejects day and night spells when moonwatch has not set the sun data' do
      UserVars.sun = {}
      expect(DRCA.day_night_ok?({ 'night' => true })).to be(false)
      expect(DRCA.day_night_ok?({ 'day' => true })).to be(false)
      expect(DRCA.day_night_ok?({ 'abbrev' => 'bless' })).to be(true)
    end

    # Real Vars returns nil for a var that was never set. The spec_helper stub
    # turns a nil sun into daytime data, so stub the getter directly. Plain
    # Ruby here, without Lich's NilClass patch: nil['night'] would raise.
    it 'rejects day and night spells without raising when UserVars.sun was never set' do
      allow(UserVars).to receive(:sun).and_return(nil)
      expect(DRCA.day_night_ok?({ 'night' => true })).to be(false)
      expect(DRCA.day_night_ok?({ 'day' => true })).to be(false)
      expect(DRCA.day_night_ok?({ 'abbrev' => 'bless' })).to be(true)
    end
  end

  # ----------------------------------------------
  # do_buffs day/night filter
  # ----------------------------------------------
  describe '.do_buffs' do
    let(:waggle_set) do
      {
        'Bless'      => { 'abbrev' => 'bless' },
        'Night Ward' => { 'abbrev' => 'nw', 'night' => true },
        'Day Ward'   => { 'abbrev' => 'dw', 'day' => true }
      }
    end
    let(:settings) { OpenStruct.new(waggle_sets: { 'outdoors' => waggle_set }, waggle_force_cambrinth: false) }
    let(:cast_names) { [] }
    let(:night) { { 'day' => false, 'night' => true } }
    let(:day) { { 'day' => true, 'night' => false } }

    before(:each) do
      DRStats.guild = 'Cleric'
      allow(DRCA).to receive(:cast_spells) { |spells, *_| cast_names.concat(spells.keys) }
    end

    after(:each) { UserVars.sun = nil }

    it 'skips day spells at night' do
      UserVars.sun = night
      DRCA.do_buffs(settings, 'outdoors')
      expect(cast_names).to eq(['Bless', 'Night Ward'])
    end

    it 'skips day spells at night when the set has no night spell' do
      UserVars.sun = night
      waggle_set.delete('Night Ward')
      DRCA.do_buffs(settings, 'outdoors')
      expect(cast_names).to eq(['Bless'])
    end

    it 'skips night spells by day' do
      UserVars.sun = day
      DRCA.do_buffs(settings, 'outdoors')
      expect(cast_names).to eq(['Bless', 'Day Ward'])
    end

    it 'casts every spell when the set has no day or night spells' do
      UserVars.sun = night
      waggle_set.delete('Night Ward')
      waggle_set.delete('Day Ward')
      waggle_set['Ease Burden'] = { 'abbrev' => 'eb' }
      DRCA.do_buffs(settings, 'outdoors')
      expect(cast_names).to eq(['Bless', 'Ease Burden'])
    end

    # Matches combat-trainer. Before, day spells were cast in this state only
    # when the set had no night spell.
    it 'skips day and night spells when moonwatch has not set the sun data' do
      UserVars.sun = {}
      DRCA.do_buffs(settings, 'outdoors')
      expect(cast_names).to eq(['Bless'])
    end

    it 'skips day spells without sun data when the set has no night spell' do
      UserVars.sun = {}
      waggle_set.delete('Night Ward')
      DRCA.do_buffs(settings, 'outdoors')
      expect(cast_names).to eq(['Bless'])
    end

    it "leaves the caller's waggle set untouched" do
      UserVars.sun = day
      waggle_set.freeze
      expect { DRCA.do_buffs(settings, 'outdoors') }.not_to raise_error
      expect(settings.waggle_sets['outdoors'].keys).to eq(['Bless', 'Night Ward', 'Day Ward'])
    end

    it 'casts night spells at night after a daytime call on the same settings' do
      UserVars.sun = day
      DRCA.do_buffs(settings, 'outdoors')
      cast_names.clear
      UserVars.sun = night
      DRCA.do_buffs(settings, 'outdoors')
      expect(cast_names).to eq(['Bless', 'Night Ward'])
    end

    it 'discerns only the auto-mana spells that are in season' do
      UserVars.sun = night
      waggle_set['Night Ward']['use_auto_mana'] = true
      waggle_set['Day Ward']['use_auto_mana'] = true
      discerned = []
      allow(DRCA).to receive(:check_discern) { |spell, _settings| discerned << spell['abbrev'] }
      DRCA.do_buffs(settings, 'outdoors')
      expect(discerned).to eq(['nw'])
    end

    it 'does nothing for an unknown set' do
      expect(DRCA).not_to receive(:cast_spells)
      expect(DRCA.do_buffs(settings, 'missing')).to be_nil
    end
  end

  # ----------------------------------------------
  # check_discern cambrinth cache
  # ----------------------------------------------
  describe '.check_discern cambrinth cache' do
    let(:settings) do
      OpenStruct.new(
        check_discern_timer_in_hours: 24,
        prep_scaling_factor: 0.8,
        cambrinth_num_charges: 3,
        cambrinth_items: three_cambrinth_items,
        cambrinth_distribute_charges: true
      )
    end

    it 'discerns again when the cambrinth items changed' do
      UserVars.discerns = {
        'bs' => { 'time_stamp' => Time.now, 'mana' => 5, 'cambrinth' => [[3, 3, 3]], 'cambrinth_caps' => [32] }
      }
      allow(DRC).to receive(:bput).and_return('The spell requires at minimum 20 mana streams and you think you can reinforce it with 50 more')
      data = DRCA.check_discern({ 'abbrev' => 'bs' }, settings)
      expect(data['cambrinth']).to eq([[4], [4], [28]])
      expect(UserVars.discerns['bs']['cambrinth_caps']).to eq([4, 4, 48])
    end

    it 'keeps the cache when the cambrinth items are unchanged' do
      UserVars.discerns = {
        'bs' => { 'time_stamp' => Time.now, 'mana' => 5, 'cambrinth' => [[2], [2], [4]], 'cambrinth_caps' => [4, 4, 48] }
      }
      expect(DRC).not_to receive(:bput)
      data = DRCA.check_discern({ 'abbrev' => 'bs' }, settings)
      expect(data['cambrinth']).to eq([[2], [2], [4]])
    end
  end

  # ----------------------------------------------
  # charge_cambrinth_items
  # ----------------------------------------------
  describe '.charge_cambrinth_items' do
    let(:settings) do
      OpenStruct.new(
        cambrinth_items: three_cambrinth_items,
        dedicated_camb_use: nil,
        cambrinth_invoke_exact_amount: true,
        cambrinth_distribute_charges: true
      )
    end

    it 'spreads a flat charge list over the items instead of repeating it' do
      expect(DRCA).to receive(:find_charge_invoke_stow).with('cambrinth earcuff', false, 4, nil, [3], true)
      expect(DRCA).to receive(:find_charge_invoke_stow).with('cambrinth anklet', false, 4, nil, [3], true)
      expect(DRCA).to receive(:find_charge_invoke_stow).with('sea urchin', true, 48, nil, [40], true)
      DRCA.charge_cambrinth_items({ 'cambrinth' => [3, 3, 40] }, settings)
    end

    it 'never charges an item past its cap from a flat list' do
      expect(DRCA).to receive(:find_charge_invoke_stow).with('sea urchin', true, 48, nil, [10, 10], true)
      DRCA.charge_cambrinth_items({ 'cambrinth' => [10, 10] }, settings)
    end

    it 'puts mana that fits nowhere into the largest item and warns' do
      expect(DRCA).to receive(:find_charge_invoke_stow).with('sea urchin', true, 48, nil, [60], true)
      DRCA.charge_cambrinth_items({ 'cambrinth' => [60] }, settings)
      expect(bold_messages.join).to include('60 mana does not fit')
      expect(bold_messages.join).to include('sea urchin')
    end

    it 'never loses mana from a flat list' do
      charged = []
      allow(DRCA).to receive(:find_charge_invoke_stow) { |*args| charged.concat(args[4]) }
      DRCA.charge_cambrinth_items({ 'cambrinth' => [30, 30, 30] }, settings)
      expect(charged.sum).to eq(90)
    end

    it 'uses a nested list as one entry per item' do
      expect(DRCA).to receive(:find_charge_invoke_stow).with('cambrinth earcuff', false, 4, nil, [1], true)
      expect(DRCA).to receive(:find_charge_invoke_stow).with('cambrinth anklet', false, 4, nil, [2], true)
      expect(DRCA).to receive(:find_charge_invoke_stow).with('sea urchin', true, 48, nil, [3], true)
      DRCA.charge_cambrinth_items({ 'cambrinth' => [[1], [2], [3]] }, settings)
    end

    it 'skips items that have no charges' do
      expect(DRCA).to receive(:find_charge_invoke_stow).with('cambrinth earcuff', false, 4, nil, [4], true)
      expect(DRCA).not_to receive(:find_charge_invoke_stow).with('cambrinth anklet', any_args)
      expect(DRCA).not_to receive(:find_charge_invoke_stow).with('sea urchin', any_args)
      DRCA.charge_cambrinth_items({ 'cambrinth' => [[4], [], []] }, settings)
    end

    it 'keeps the old behaviour for a flat list and a single item' do
      settings.cambrinth_items = [{ 'name' => 'armband', 'cap' => 32, 'stored' => false }]
      expect(DRCA).to receive(:find_charge_invoke_stow).with('armband', false, 32, nil, [10, 10], true)
      DRCA.charge_cambrinth_items({ 'cambrinth' => [10, 10] }, settings)
    end

    # cambrinth_cap drives the arcana check in this path, not a charge limit. Many
    # profiles charge well past it on purpose, so a single item must not be capped.
    it 'charges a single item past its cap when the config asks for it' do
      settings.cambrinth_items = [{ 'name' => 'cam armband', 'cap' => 32, 'stored' => false }]
      expect(DRCA).to receive(:find_charge_invoke_stow).with('cam armband', false, 32, nil, [25, 25], true)
      DRCA.charge_cambrinth_items({ 'cambrinth' => [25, 25] }, settings)
    end

    it 'charges a single item with a value larger than its cap' do
      settings.cambrinth_items = [{ 'name' => 'cambrinth ring', 'cap' => 5, 'stored' => false }]
      expect(DRCA).to receive(:find_charge_invoke_stow).with('cambrinth ring', false, 5, nil, [48], true)
      DRCA.charge_cambrinth_items({ 'cambrinth' => [48] }, settings)
    end

    it 'does nothing when there are no charges' do
      expect(DRCA).not_to receive(:find_charge_invoke_stow)
      DRCA.charge_cambrinth_items({ 'cambrinth' => nil }, settings)
      DRCA.charge_cambrinth_items({ 'cambrinth' => [] }, settings)
    end
  end

  # ----------------------------------------------
  # cambrinth_distribute_charges off: the default path must not change
  # ----------------------------------------------
  describe 'default cambrinth behaviour (cambrinth_distribute_charges unset)' do
    let(:settings) do
      OpenStruct.new(
        prep_scaling_factor: 0.8,
        cambrinth_num_charges: 3,
        cambrinth_items: three_cambrinth_items,
        dedicated_camb_use: nil,
        cambrinth_invoke_exact_amount: true
      )
    end

    it 'splits discern mana by cap ratio, cap overflow included' do
      discern_data = {}
      DRCA.calculate_mana(20, 50, discern_data, false, settings)
      expect(discern_data['mana']).to eq(20)
      expect(discern_data['cambrinth']).to eq([[7], [7], [7, 7, 7]])
    end

    it 'records no cambrinth caps signature' do
      discern_data = {}
      DRCA.calculate_mana(20, 50, discern_data, false, settings)
      expect(discern_data).not_to have_key('cambrinth_caps')
    end

    it 'charges a flat list into every item' do
      expect(DRCA).to receive(:find_charge_invoke_stow).with('cambrinth earcuff', false, 4, nil, [3, 3, 40], true)
      expect(DRCA).to receive(:find_charge_invoke_stow).with('cambrinth anklet', false, 4, nil, [3, 3, 40], true)
      expect(DRCA).to receive(:find_charge_invoke_stow).with('sea urchin', true, 48, nil, [3, 3, 40], true)
      DRCA.charge_cambrinth_items({ 'cambrinth' => [3, 3, 40] }, settings)
    end

    it 'gives a nested list one entry per item' do
      expect(DRCA).to receive(:find_charge_invoke_stow).with('cambrinth earcuff', false, 4, nil, [1], true)
      expect(DRCA).to receive(:find_charge_invoke_stow).with('cambrinth anklet', false, 4, nil, [2], true)
      expect(DRCA).to receive(:find_charge_invoke_stow).with('sea urchin', true, 48, nil, [3], true)
      DRCA.charge_cambrinth_items({ 'cambrinth' => [[1], [2], [3]] }, settings)
    end

    it 'ignores a changed cambrinth item list and keeps the cache' do
      UserVars.discerns = {
        'bs' => { 'time_stamp' => Time.now, 'mana' => 5, 'cambrinth' => [[3, 3, 3]] }
      }
      settings.check_discern_timer_in_hours = 24
      expect(DRC).not_to receive(:bput)
      data = DRCA.check_discern({ 'abbrev' => 'bs' }, settings)
      expect(data['cambrinth']).to eq([[3, 3, 3]])
    end
  end

  describe '.allocate_cambrinth_charges' do
    it 'fills each item up to its cap in configured order' do
      expect(DRCA.allocate_cambrinth_charges(20, three_cambrinth_items, 3))
        .to eq([[[4], [4], [12]], 0])
    end

    it 'uses the small items at every size of discern' do
      [13, 20, 26, 36, 50, 56].each do |mana|
        distribution, = DRCA.allocate_cambrinth_charges(mana, three_cambrinth_items, 3)
        expect(distribution[0]).to eq([4])
        expect(distribution[1]).to eq([4])
      end
    end

    it 'spends spare charges on the largest charge' do
      # One item, two charges: 22 mana becomes two charges of 11, not one of 22.
      items = [{ 'name' => 'armband', 'cap' => 32 }]
      expect(DRCA.allocate_cambrinth_charges(22, items, 2)).to eq([[[11, 11]], 0])
    end

    it 'leaves a spare charge unused when it would not make any charge smaller' do
      expect(DRCA.allocate_cambrinth_charges(8, three_cambrinth_items, 3))
        .to eq([[[4], [4]], 0])
    end

    it 'reports mana that fits in no item' do
      expect(DRCA.allocate_cambrinth_charges(60, three_cambrinth_items, 3))
        .to eq([[[4], [4], [48]], 4])
    end

    it 'keeps the largest items when there are more items than charges' do
      expect(DRCA.allocate_cambrinth_charges(40, three_cambrinth_items, 1))
        .to eq([[[], [], [40]], 0])
    end

    it 'returns nothing when there is no mana or no charge budget' do
      expect(DRCA.allocate_cambrinth_charges(0, three_cambrinth_items, 3)).to eq([[], 0])
      expect(DRCA.allocate_cambrinth_charges(20, three_cambrinth_items, 0)).to eq([[], 20])
      expect(DRCA.allocate_cambrinth_charges(20, [], 3)).to eq([[], 20])
    end

    it 'conserves mana, respects every cap and the charge budget' do
      configs = [three_cambrinth_items,
                 [{ 'name' => 'ring', 'cap' => 4 }, { 'name' => 'armband', 'cap' => 32 }],
                 [{ 'name' => 'armband', 'cap' => 32 }]]
      configs.each do |items|
        (0..120).each do |mana|
          (1..6).each do |num_charges|
            distribution, leftover = DRCA.allocate_cambrinth_charges(mana, items, num_charges)
            expect(distribution.flatten.sum + leftover).to eq(mana)
            expect(distribution.flatten.length).to be <= num_charges
            expect(distribution.flatten).to all(be > 0)
            distribution.each_with_index { |c, i| expect(c.sum).to be <= items[i]['cap'] }
          end
        end
      end
    end
  end
end
