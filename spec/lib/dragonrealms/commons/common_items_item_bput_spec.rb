# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'timeout'
require_relative '../../../../lib/dragonrealms/commons/common'
require_relative '../../../../lib/dragonrealms/commons/common-items'
require_relative '../../../../lib/dragonrealms/commons/equipmanager'

# DRCI.item_bput -- the wear/remove replies a player lists in their gear --
# through the real DRC.bput, against a small model of the game stream: each
# send queues that send's replies and get? reads them back in order. Every
# example is bounded well below BPUT_DEFAULT_TIMEOUT, so a reply nothing
# matched fails the example instead of waiting 15 seconds.
#
# The quiver replies stand for replies no built-in pattern knows; the first
# examples pin that. The other replies are verbatim from game logs.
RSpec.describe 'DRCI.item_bput through the real DRC.bput' do
  let(:drc) { Lich::DragonRealms::DRC }
  let(:drci) { Lich::DragonRealms::DRCI }
  let(:gear_messages) { Lich::DragonRealms::GearMessages }
  let(:player_success) { Lich::DragonRealms::DRCI::PlayerSuccess }
  let(:buffer) { [] }
  let(:sent) { [] }
  let(:replies) { [] }
  let(:unhook) { 'You unhook your quiver from your belt.' }
  let(:hook) { 'You hook your quiver onto your belt.' }
  let(:not_worn) { "You aren't wearing that." }
  let(:quick) { { 'timeout' => 0.05, 'suppress_no_match' => true } }

  before do
    gear_messages.reset!
    Lich::Messaging.clear_messages!
    allow(drc).to receive(:waitrt?)
    allow(drc).to receive(:clear) { buffer.clear }
    allow(drc).to receive(:pause) { |_seconds| sleep(0.001) }
    allow(drc).to receive(:get?) { buffer.shift }
    # replies: the same Array for every send, or a Hash of command => Array.
    allow(drc).to receive(:put) do |message|
      sent << message
      buffer.concat(replies.is_a?(Hash) ? replies.fetch(message, []) : replies)
    end
  end

  after { gear_messages.reset! }

  # The player's gear: one quiver entry with the given keys.
  def quiver(**keys)
    allow(gear_messages).to receive(:get_settings).and_return(OpenStruct.new(gear: [{ name: 'quiver', is_worn: true, **keys }]))
  end

  def bounded(&block)
    Timeout.timeout(3, &block)
  end

  def warnings
    Lich::Messaging.messages.select { |m| m[:type] == 'warn' }.map { |m| m[:message] }.join("\n")
  end

  it 'uses replies no built-in wear or remove pattern matches' do
    remove = drci::REMOVE_ITEM_SUCCESS_PATTERNS + drci::REMOVE_ITEM_FAILURE_PATTERNS
    wear = drci::WEAR_ITEM_SUCCESS_PATTERNS + drci::WEAR_ITEM_FAILURE_PATTERNS
    expect(remove.none? { |p| p.match?(unhook) }).to be(true)
    expect(wear.none? { |p| p.match?(hook) }).to be(true)
  end

  describe 'DRCI.remove_item?' do
    context 'with the reply listed as the item\'s remove_text' do
      before { quiver(remove_text: 'You unhook your quiver from your belt') }

      let(:replies) { [unhook] }

      it 'returns true at once' do
        expect(bounded { drci.remove_item?('quiver') }).to be(true)
        expect(sent).to eq(['remove my quiver'])
      end

      it 'marks the reply as a frozen PlayerSuccess' do
        result = bounded { drci.item_bput('remove my quiver', drci::REMOVE_ITEM_SUCCESS_PATTERNS, drci::REMOVE_ITEM_FAILURE_PATTERNS) }
        expect(result).to be_a(player_success)
        expect(result).to eq(unhook) # the whole line, not just the configured text
        expect(result).to be_frozen
      end
    end

    context 'when the game says it in different spacing and case, after a timer tag' do
      before { quiver(remove_text: 'you unhook YOUR quiver from your belt') }

      let(:replies) { ["<dialogData id='AimTimerDialog'><timer id='firingTimer' value='0' /> </dialogData>You unhook  your quiver from your belt."] }

      it 'returns true' do
        expect(bounded { drci.remove_item?('quiver') }).to be(true)
      end
    end

    context 'when someone says the reply first' do
      before { quiver(remove_text: 'You unhook your quiver from your belt') }

      let(:replies) { ['Bob says, "You unhook your quiver from your belt."', not_worn] }

      it 'does not take the speech as the reply' do
        expect(bounded { drci.remove_item?('quiver') }).to be(false)
      end
    end

    context 'when a lazy remove_text is also the start of a built-in failure' do
      before { quiver(remove_text: "You aren't wearing") }

      let(:replies) { [not_worn] }

      it 'returns false: the built-in failure wins the line' do
        expect(bounded { drci.remove_item?('quiver') }).to be(false)
      end

      it 'warned that the text does not name the item' do
        bounded { drci.remove_item?('quiver') }
        expect(warnings).to include('does not mention "quiver"')
      end
    end

    context 'when the remove_text is also the start of a built-in success' do
      before { quiver(remove_text: 'You remove a cloak') }

      let(:replies) { ['You remove a cloak.'] }

      it 'returns the built-in match, not a PlayerSuccess' do
        result = bounded { drci.item_bput('remove my cloak', drci::REMOVE_ITEM_SUCCESS_PATTERNS, drci::REMOVE_ITEM_FAILURE_PATTERNS) }
        expect(result).not_to be_a(player_success)
        expect(drci::REMOVE_ITEM_SUCCESS_PATTERNS.any? { |p| p.match?(result) }).to be(true)
      end
    end

    # bput returns only the matched text. A caller pattern that does not
    # match its own match text must still not have its reply counted as the
    # player's: the player's reply has to match too.
    context 'when a caller pattern does not match its own match text' do
      before { quiver(remove_text: 'You unhook your quiver from your belt') }

      let(:replies) { ['Dropping your shoulder free, you work loose.'] }

      it 'does not count its reply as a PlayerSuccess' do
        result = bounded { drci.item_bput('remove my quiver', [/^Dropping your shoulder \b/]) }
        expect(result).to eq('Dropping your shoulder ')
        expect(result).not_to be_a(player_success)
      end
    end

    # A gear pattern runs to the end of the line, so bput returns the whole
    # line -- the one every caller pattern already missed. An end-anchored
    # caller pattern that matches only the configured text must not hide the
    # player's win.
    context 'with an end-anchored caller pattern that matches only the configured text' do
      before { quiver(wear_text: 'You hook your quiver') }

      let(:replies) { [hook] }

      it 'still returns a PlayerSuccess' do
        result = bounded { drci.item_bput('wear my quiver', [/^You hook your quiver$/]) }
        expect(result).to be_a(player_success)
        expect(result).to eq(hook)
      end
    end

    context 'when the command goes unanswered' do
      before { quiver(remove_text: 'You unhook your quiver from your belt') }

      it 'returns the empty reply, not a PlayerSuccess' do
        result = bounded { drci.item_bput('remove my quiver', quick, drci::REMOVE_ITEM_SUCCESS_PATTERNS) }
        expect(result).to eq('')
        expect(result).not_to be_a(player_success)
      end
    end
  end

  describe 'DRCI.wear_item?' do
    before { quiver(wear_text: 'You hook your quiver onto your belt') }

    let(:replies) { [hook] }

    it 'returns true for the item\'s wear_text' do
      expect(bounded { drci.wear_item?('quiver') }).to be(true)
      expect(sent).to eq(['wear my quiver'])
    end
  end

  describe 'the verb' do
    it 'selects only that verb\'s replies' do
      quiver(remove_text: 'You hook your quiver onto your belt')
      replies.replace([hook])
      expect(bounded { drci.item_bput('wear my quiver', quick, drci::WEAR_ITEM_SUCCESS_PATTERNS) }).to eq('')
      expect(bounded { drci.item_bput('remove my quiver', quick, drci::REMOVE_ITEM_SUCCESS_PATTERNS) }).to be_a(player_success)
    end

    it 'never reads the gear for a verb without player replies' do
      expect(gear_messages).not_to receive(:get_settings)
      replies.replace([unhook])
      expect(bounded { drci.item_bput('stow my quiver', /^You unhook/) }).to eq('You unhook')
    end

    it 'leaves bput\'s arguments unchanged when no gear entry lists a reply' do
      quiver
      expect(drc).to receive(:bput).with('remove my cloak', drci::REMOVE_ITEM_SUCCESS_PATTERNS, drci::REMOVE_ITEM_FAILURE_PATTERNS).and_return('')
      drci.item_bput('remove my cloak', drci::REMOVE_ITEM_SUCCESS_PATTERNS, drci::REMOVE_ITEM_FAILURE_PATTERNS)
    end

    it 'puts the player replies after every caller pattern' do
      quiver(remove_text: 'You unhook your quiver from your belt')
      expect(drc).to receive(:bput) do |command, *args|
        expect(command).to eq('remove my quiver')
        expect(args[0..1]).to eq([drci::REMOVE_ITEM_SUCCESS_PATTERNS, drci::REMOVE_ITEM_FAILURE_PATTERNS])
        expect(args.last).to eq(gear_messages.reply_pattern('You unhook your quiver from your belt'))
        ''
      end
      drci.item_bput('remove my quiver', drci::REMOVE_ITEM_SUCCESS_PATTERNS, drci::REMOVE_ITEM_FAILURE_PATTERNS)
    end
  end

  # Ordinary scripts run with Lich::DragonRealms in scope, not DRCI.
  describe 'the item_bput YARD example' do
    it 'runs as written in Lich::DragonRealms scope' do
      source = File.read(File.join(LIB_DIR, 'dragonrealms', 'commons', 'common-items.rb'))
      block = source[/# @example\n((?:\s*#   .*\n)+)\s*def item_bput/, 1]
      code = block.lines.map { |line| line.sub(/\A\s*#   /, '') }.join
      quiver
      replies.replace(['You remove a cloak.'])
      expect(bounded { Lich::DragonRealms.module_eval(code) }).to be(true)
      expect(sent).to eq(['remove my cloak'])
    end
  end

  describe 'EquipmentManager' do
    let(:settings) { double('settings', gear_sets: {}, sort_auto_head: false, gear: []) }
    let(:em) { Lich::DragonRealms::EquipmentManager.new(settings) }

    before do
      allow(em).to receive(:waitrt?)
      allow(DRC).to receive(:left_hand).and_return(nil)
      allow(DRC).to receive(:right_hand).and_return(nil)
    end

    it 'remove_item takes the success branch for a PlayerSuccess' do
      item = double('item', short_name: 'quiver', transforms_to: nil, tie_to: nil, wield: nil, container: 'pack')
      quiver(remove_text: 'You unhook your quiver from your belt')
      replies.replace([unhook])
      expect(em).to receive(:stow_by_type).with(item)
      expect(DRCI).not_to receive(:lower_item?)
      bounded { em.remove_item(item) }
    end

    it 'wear goes through stow_helper and succeeds on the wear_text' do
      quiver(wear_text: 'You hook your quiver onto your belt')
      replies.replace([hook])
      result = bounded do
        em.send(:stow_helper, 'wear my quiver', 'quiver', *DRCI::WEAR_ITEM_SUCCESS_PATTERNS, failure_patterns: DRCI::WEAR_ITEM_FAILURE_PATTERNS)
      end
      expect(result).to be(true)
    end

    # get_item_helper also matches any "You ... quiver" line, so this reply
    # leaves the item out; it decides from the hands, so the reply only has
    # to end the wait.
    it 'get_item_helper for a worn item ends the wait on the remove_text' do
      item = double('item', short_name: 'quiver', short_regex: /quiver/, name: 'quiver', transforms_to: nil,
                            transform_verb: 'turn', transform_text: 'turns')
      quiver(remove_text: 'You unhook it from your belt')
      replies.replace(['You unhook it from your belt.'])
      allow(em).to receive(:item_noun_in_hands?).and_return(true)
      expect(bounded { em.send(:get_item_helper, item, :worn) }).to be(true)
      expect(sent).to eq(['remove my quiver'])
    end
  end

  describe 'the built-in patterns item_bput classifies against' do
    # A positive lookaround, \B or \G anywhere, or a \b next to a non-word
    # character at the start or end of the pattern.
    not_self_matching = /\(\?<?=|\\[BG]|\A\^?\\b(?:(?!\#\{)[^\w\\(\[]|\\[sW])|(?:[^\w\\)\]}*+?]|\\[sW])\\b\$?\z/
    # A /.../ regex literal on a source line (these files have no division).
    regex_literal = %r{(?<![\w)\]])/((?:\\.|[^/\\\n])+)/[imxo]*}

    it 'recognises each form it rejects' do
      ['^You (?=x)', '(?<=x)y', 'a\\B', '\\Gx', '^Dropping your shoulder \\b', '^\\b x', 'a\\s\\b', '\\b\\Wx'].each do |source|
        expect(source).to match(not_self_matching), source
      end
      ['^You (?:\\w+ly )?tie\\b', '\\bsword', "\\b\#{noun}\\b", "you draw (?!\\w+'s wounds)", '^You .*\\bsling'].each do |source|
        expect(source).not_to match(not_self_matching), source
      end
    end

    it 'has none of them in any DRCI or EquipmentManager pattern constant' do
      [Lich::DragonRealms::DRCI, Lich::DragonRealms::EquipmentManager].each do |mod|
        mod.constants.each do |name|
          Array(mod.const_get(name)).grep(Regexp).each do |pattern|
            expect(pattern.source).not_to match(not_self_matching), "#{mod}::#{name} has #{pattern.inspect}"
          end
        end
      end
    end

    it 'finds the regex literals on a line' do
      expect('x = [/^You (?=y)/, /b\\/c/i] if a'.scan(regex_literal).flatten).to eq(['^You (?=y)', 'b\\/c'])
    end

    it 'has none in the inline patterns either, apart from one String#sub' do
      %w[common-items.rb equipmanager.rb].each do |file|
        lines = File.readlines(File.join(LIB_DIR, 'dragonrealms', 'commons', file))
        offenders = lines.each_with_index.flat_map do |line, index|
          next [] if line.lstrip.start_with?('#') || line.include?('.sub(/ and (?=a|an|some)/')

          line.scan(regex_literal).flatten.select { |source| source.match?(not_self_matching) }.map { |source| "#{file}:#{index + 1}: /#{source}/" }
        end
        expect(offenders).to eq([])
      end
    end
  end
end
