# frozen_string_literal: true

require_relative '../../spec_helper'

require File.join(LIB_DIR, 'dragonrealms', 'gear_messages.rb')
require File.join(LIB_DIR, 'dragonrealms', 'custom_substitutions.rb')
require 'common/settings_transformer'
require 'common/setup_files'
require 'tmpdir'

# GearMessages turns the wear/remove replies a player lists on their gear
# entries into success patterns. Attacks: malformed entries and values, text
# that must stay literal, matching that must stay anchored, the noun warning,
# and the memo/reset boundary.
RSpec.describe Lich::DragonRealms::GearMessages do
  let(:sling) { { adjective: 'spidersilk', name: 'sling', is_worn: true } }

  before(:each) do
    described_class.reset!
    Lich::Messaging.clear_messages!
  end

  after { described_class.reset! }

  def gear(*entries)
    allow(described_class).to receive(:get_settings).and_return(OpenStruct.new(gear: entries))
  end

  def warnings
    Lich::Messaging.messages.select { |m| m[:type] == 'warn' }.map { |m| m[:message] }.join("\n")
  end

  def matches?(verb, line)
    described_class.patterns(verb).any? { |pattern| pattern.match?(line) }
  end

  describe '.patterns' do
    it 'builds the remove and wear patterns from the matching keys' do
      gear(sling.merge(remove_text: 'You yank your sling off your belt', wear_text: 'You slip your sling onto your belt'))
      expect(matches?('remove', 'You yank your sling off your belt and place the finger loop')).to be(true)
      expect(matches?('remove', 'You slip your sling onto your belt.')).to be(false)
      expect(matches?('wear', 'You slip your sling onto your belt.')).to be(true)
    end

    it 'accepts a list of replies' do
      gear(sling.merge(remove_text: ['You yank your sling off your belt', 'You quietly yank your sling free']))
      expect(described_class.patterns('remove').size).to eq(2)
      expect(matches?('remove', 'You quietly yank your sling free.')).to be(true)
    end

    it 'accepts String keys as well as Symbol keys' do
      gear('name' => 'sling', 'remove_text' => 'You yank your sling off your belt')
      expect(matches?('remove', 'You yank your sling off your belt.')).to be(true)
    end

    it 'deduplicates the same reply listed on two entries' do
      gear(sling.merge(remove_text: 'You yank your sling off your belt'), sling.merge(remove_text: 'You yank your sling off your belt'))
      expect(described_class.patterns('remove').size).to eq(1)
    end

    it 'returns no patterns when no entry lists a reply' do
      gear(sling)
      expect(described_class.patterns('remove')).to eq([])
      expect(warnings).to eq('')
    end

    it 'returns no patterns when settings are missing, not a list, or raise' do
      allow(described_class).to receive(:get_settings).and_return(nil)
      expect(described_class.patterns('remove')).to eq([])
      described_class.reset!
      allow(described_class).to receive(:get_settings).and_return(OpenStruct.new(gear: { name: 'sling' }))
      expect(described_class.patterns('remove')).to eq([])
      described_class.reset!
      allow(described_class).to receive(:get_settings).and_raise(StandardError, 'boom')
      expect(described_class.patterns('remove')).to eq([])
    end

    it 'ignores an entry that is not a map' do
      gear('sling', sling.merge(remove_text: 'You yank your sling off your belt'))
      expect(described_class.patterns('remove').size).to eq(1)
    end

    it 'drops each invalid value with its entry and position named, and keeps the rest' do
      gear({ name: 'cloak', remove_text: 42 }, sling.merge(remove_text: ['You yank your sling off your belt', '', '   ', nil, :sym]))
      expect(described_class.patterns('remove').size).to eq(1)
      expect(warnings).to include('gear[0] (cloak) remove_text skipped -- expected the reply text, got 42')
      expect(warnings).to include('gear[1] (spidersilk sling) remove_text[1] skipped', 'remove_text[2] skipped',
                                  'remove_text[3] skipped', 'remove_text[4] skipped')
    end

    it 'caches the patterns until reset!' do
      gear(sling.merge(remove_text: 'You yank your sling off your belt'))
      first = described_class.patterns('remove')
      gear(sling.merge(remove_text: 'You whip your sling off your belt'))
      expect(described_class.patterns('remove')).to equal(first)
      described_class.reset!
      expect(matches?('remove', 'You whip your sling off your belt')).to be(true)
    end

    it 'reports each problem once, not on every lookup' do
      gear({ name: 'cloak', remove_text: 42 })
      3.times { described_class.patterns('remove') }
      expect(warnings.scan('skipped').size).to eq(1)
    end

    it 'raises for a verb it has no key for' do
      expect { described_class.patterns('stow') }.to raise_error(ArgumentError, /unsupported verb "stow"/)
    end
  end

  # The player's case from elanthia-online/lich-5#2762: texts added to a gear
  # entry after the patterns were first built. The real SetupFiles reads real
  # YAML here; only GearMessages' get_settings is pointed at it, as the
  # global get_settings is in Lich.
  describe 'after the player edits their settings' do
    let(:tmpdir) { Dir.mktmpdir('gear-messages-test') }
    let(:setup_file) { File.join(tmpdir, 'profiles', 'TestChar-setup.yaml') }
    let(:setup_files) { Lich::Common::SetupFiles.new }
    let(:shadowskin) { { name: 'shadowskin', adjective: 'somber', is_worn: true, hinders_lockpicking: true } }
    let(:remove_line) { "You claw at the shadowskin covering your neck, finally forcing it to release a sliver of its grip." }

    def write_gear(*entries)
      File.write(setup_file, { gear: entries }.to_yaml)
    end

    # Login: post_startup_checks reloads $setupfiles, then resets the memo.
    def login_with(*entries)
      write_gear(*entries)
      setup_files.reload
      described_class.reset!
    end

    # The player saves the YAML, then a script reads its settings (any
    # script start, weararmor included).
    def edit_to(*entries)
      write_gear(*entries)
      setup_files.get_settings
    end

    around do |example|
      saved = $setupfiles
      example.run
    ensure
      $setupfiles = saved
    end

    before do
      stub_const('SCRIPT_DIR', tmpdir)
      FileUtils.mkdir_p(File.dirname(setup_file))
      File.write(File.join(tmpdir, 'profiles', 'base.yaml'), {}.to_yaml)
      allow(File).to receive(:mtime).and_return(Time.at(0)) # content alone must decide
      allow(setup_files).to receive(:checkname).and_return('TestChar')
      allow(setup_files).to receive(:echo)
      $setupfiles = setup_files
      allow(described_class).to receive(:get_settings) { setup_files.get_settings }
    end

    after { FileUtils.remove_entry(tmpdir, true) }

    it 'uses texts added after the patterns were built once a script reads the settings' do
      login_with(shadowskin)
      expect(described_class.patterns('remove')).to eq([])
      expect(described_class.patterns('wear')).to eq([])

      edit_to(shadowskin.merge(remove_text: 'You claw at the shadowskin', wear_text: 'As you move to wear a shroud of somber shadowskin'))
      expect(matches?('remove', remove_line)).to be(true)
      expect(matches?('wear', 'As you move to wear a shroud of somber shadowskin, it surges forward against your body.')).to be(true)
    end

    it 'drops a text the player removes' do
      login_with(shadowskin.merge(remove_text: 'You claw at the shadowskin'))
      expect(matches?('remove', remove_line)).to be(true)

      edit_to(shadowskin)
      expect(described_class.patterns('remove')).to eq([])
    end

    it 'keeps the built patterns while the settings files are unchanged' do
      login_with(shadowskin.merge(remove_text: 'You claw at the shadowskin'))
      first = described_class.patterns('remove')
      3.times { setup_files.get_settings }
      expect(described_class.patterns('remove')).to equal(first)
    end

    it 'keeps the built patterns until something reads the settings' do
      login_with(shadowskin)
      expect(described_class.patterns('remove')).to eq([])
      write_gear(shadowskin.merge(remove_text: 'You claw at the shadowskin'))
      expect(described_class.patterns('remove')).to eq([])
    end

    it 'never serves stale patterns when its own settings read is the first to see an edit' do
      login_with(shadowskin)
      write_gear(shadowskin.merge(remove_text: 'You claw at the shadowskin'))
      expect(matches?('remove', remove_line)).to be(true) # first build, reads the edit
      expect(matches?('remove', remove_line)).to be(true) # rebuilt once, same result
    end

    # An install from before dr-scripts moved base-empty.yaml to profiles/
    # can have both copies; the settings transformer reads it with
    # get_data('empty') after every get_settings.
    it 'keeps both memos across unchanged reads with base-empty.yaml in profiles and data' do
      subs = Lich::DragonRealms::CustomSubstitutions
      subs.reset!
      allow(subs).to receive(:get_settings) { setup_files.get_settings }
      FileUtils.mkdir_p(File.join(tmpdir, 'data'))
      File.write(File.join(tmpdir, 'profiles', 'base-empty.yaml'), { empty_values: {} }.to_yaml)
      File.write(File.join(tmpdir, 'data', 'base-empty.yaml'), { empty_values: {} }.to_yaml)
      File.write(setup_file, { gear: [shadowskin.merge(remove_text: 'You claw at the shadowskin')], custom_names: %w[tug] }.to_yaml)
      setup_files.reload
      described_class.reset!

      patterns = described_class.patterns('remove')
      names = subs.resolve(:custom_names, [], type: :names)
      3.times do
        setup_files.get_settings
        setup_files.get_data('empty')
        expect(described_class.patterns('remove')).to equal(patterns)
        expect(subs.resolve(:custom_names, [], type: :names)).to equal(names)
      end

      File.write(setup_file, { gear: [shadowskin.merge(remove_text: 'You rip the shadowskin free')], custom_names: %w[drop] }.to_yaml)
      setup_files.get_settings
      expect(matches?('remove', 'You rip the shadowskin free.')).to be(true)
      expect(subs.resolve(:custom_names, [], type: :names)).to eq(%w[drop])
    ensure
      subs&.reset!
    end

    it 'reports a text problem again after an edit, once' do
      login_with(shadowskin.merge(wear_text: 'As you move to wear'))
      2.times { described_class.patterns('wear') }
      expect(warnings.scan('does not mention').size).to eq(1)

      edit_to(shadowskin.merge(wear_text: 'As you move to don'))
      2.times { described_class.patterns('wear') }
      expect(warnings.scan('does not mention').size).to eq(2)
    end
  end

  describe 'the noun warning' do
    it 'warns when a reply does not name the item, and still uses it' do
      gear(sling.merge(remove_text: 'You yank it off your belt'))
      expect(described_class.patterns('remove').size).to eq(1)
      expect(warnings).to include('gear[0] (spidersilk sling) remove_text warning', 'does not mention "sling"')
    end

    it 'is quiet when the reply names the item, in any case' do
      gear(sling.merge(remove_text: 'You yank your SLING off your belt'))
      described_class.patterns('remove')
      expect(warnings).to eq('')
    end

    it 'needs the noun as a whole word' do
      gear(sling.merge(remove_text: 'You yank your slingshot off your belt'))
      described_class.patterns('remove')
      expect(warnings).to include('does not mention "sling"')
    end

    it 'checks the noun, not the adjective' do
      gear(sling.merge(remove_text: 'You yank the spidersilk thing off your belt'))
      described_class.patterns('remove')
      expect(warnings).to include('does not mention "sling"')
    end

    it 'skips the check for an entry with no name' do
      gear({ remove_text: 'You yank it off your belt' })
      described_class.patterns('remove')
      expect(warnings).to eq('')
    end

    it 'warns about non-ASCII text, and still uses it' do
      gear(sling.merge(remove_text: "You yank your sling off your belt#{[0x2019].pack('U')}s loop"))
      expect(described_class.patterns('remove').size).to eq(1)
      expect(warnings).to include('contains non-ASCII characters')
    end
  end

  describe '.reply_pattern' do
    let(:pattern) { described_class.reply_pattern('You yank your sling off your belt') }

    it 'matches at the start of a line, ignoring case' do
      expect(pattern.match?('you YANK your sling off your belt and place')).to be(true)
    end

    it 'lets any run of spaces match any run of whitespace' do
      expect(described_class.reply_pattern("You  yank\tyour sling").match?('You yank  your sling off')).to be(true)
    end

    it 'allows leading XML tags on the line' do
      expect(pattern.match?("<dialogData id='AimTimerDialog'><timer id='firingTimer' value='0' /> </dialogData>You yank your sling off your belt")).to be(true)
      expect(pattern.match?("<dialogData id='x'></dialogData>You yank your sling off your belt")).to be(true)
    end

    it 'does not match the text mid-line, as when someone says it' do
      expect(pattern.match?('Bob says, "You yank your sling off your belt."')).to be(false)
    end

    it 'treats regex characters as literal text' do
      literal = described_class.reply_pattern('You yank your .45 sling (gently)?')
      expect(literal.match?('You yank your .45 sling (gently)?')).to be(true)
      expect(literal.match?('You yank your x45 sling gently')).to be(false)
    end

    it 'matches through to the end of the line, so bput returns the whole line' do
      line = 'You yank your sling off your belt and place the finger loop.'
      expect(line[pattern]).to eq(line)
    end

    it 'matches its own match text, as player_match? needs' do
      text = 'You yank your sling off your belt and place the loop.'[pattern]
      expect(pattern.match?(text)).to be(true)
    end
  end
end
