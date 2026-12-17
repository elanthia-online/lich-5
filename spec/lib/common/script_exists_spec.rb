# frozen_string_literal: true

require_relative '../../spec_helper'
require 'tmpdir'
require 'fileutils'

# Script.exists? answers "is there a script with exactly this name?" against a
# real directory tree (no File/Dir stubs), so it also catches regressions in
# behavior that a stubbed filesystem would hide.
#
# Policy pinned here: a bare name is matched exactly. It does not prefix-match
# the way Script.start does ('auto' does not find autostart.lic). Case follows
# the filesystem (File.exist?), so the case-mismatch assertion only runs on
# case-sensitive filesystems. It does find scripts in
# custom/<subdir>/, which Script.start also searches. .lich files are still
# accepted, as they always were.
RSpec.describe 'Lich::Common::Script.exists?' do
  let(:script_class) { Lich::Common::Script }

  before(:context) do
    require_relative '../../../lib/common/script'
  end

  after(:context) do
    %i[SubScript ExecScript WizardScript Script Scripting TRUSTED_SCRIPT_BINDING].each do |const_name|
      Lich::Common.send(:remove_const, const_name) if Lich::Common.const_defined?(const_name, false)
    end
    $LOADED_FEATURES.delete_if { |path| path.end_with?('/lib/common/script.rb') }
  end

  before do
    @dir = Dir.mktmpdir('lich-scripts')
    stub_const('SCRIPT_DIR', @dir)
  end

  after do
    FileUtils.remove_entry(@dir)
  end

  def touch(*parts)
    path = File.join(@dir, *parts)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, '')
  end

  describe 'bare names that resolve today (must keep resolving)' do
    it 'finds a script in the scripts root' do
      touch('rootone.lic')
      expect(script_class.exists?('rootone')).to be true
    end

    it 'finds a script in custom/' do
      touch('custom', 'customone.lic')
      expect(script_class.exists?('customone')).to be true
    end

    %w[lic rb cmd wiz lic.gz rb.gz cmd.gz wiz.gz lich].each do |ext|
      it "finds a root script with the .#{ext} extension" do
        touch("extone.#{ext}")
        expect(script_class.exists?('extone')).to be true
      end

      it "finds a custom/ script with the .#{ext} extension" do
        touch('custom', "extone.#{ext}")
        expect(script_class.exists?('extone')).to be true
      end
    end

    it 'returns false for a script that is not installed' do
      touch('other.lic')
      expect(script_class.exists?('ghost')).to be false
    end
  end

  describe 'custom/<subdir>/ scripts' do
    it 'finds a script in custom/<subdir>/ (fails at base, which only looked in custom/)' do
      touch('custom', 'owner-repo', 'subby.lic')
      expect(script_class.exists?('subby')).to be true
    end

    it 'does not look deeper than one subdirectory' do
      touch('custom', 'a', 'b', 'deep.lic')
      expect(script_class.exists?('deep')).to be false
    end
  end

  describe 'a configured scripts directory whose name contains glob characters' do
    it 'treats it as a literal path, not a pattern' do
      configured = File.join(@dir, 'scripts[1]')
      sibling = File.join(@dir, 'scripts1')
      FileUtils.mkdir_p(File.join(configured, 'custom', 'pack'))
      File.write(File.join(configured, 'custom', 'pack', 'installed.lic'), '')
      FileUtils.mkdir_p(File.join(sibling, 'custom'))
      File.write(File.join(sibling, 'custom', 'elsewhere.lic'), '')
      stub_const('SCRIPT_DIR', configured)

      expect(script_class.exists?('installed')).to be true
      expect(script_class.exists?('elsewhere')).to be false
    end
  end

  describe 'names with an explicit extension' do
    it 'finds a root script by its file name' do
      touch('explicit.lic')
      expect(script_class.exists?('explicit.lic')).to be true
    end

    it 'finds a custom/ script by its file name' do
      touch('custom', 'explicit.rb')
      expect(script_class.exists?('explicit.rb')).to be true
    end

    it 'finds a .lich file by its file name' do
      touch('explicit.lich')
      expect(script_class.exists?('explicit.lich')).to be true
    end

    it 'returns false when the file is not there' do
      touch('explicit.lic')
      expect(script_class.exists?('missing.lic')).to be false
    end
  end

  describe 'names with a path separator' do
    it 'returns nil without touching the filesystem layout' do
      touch('sub', 'inner.lic')
      expect(script_class.exists?('sub/inner')).to be_nil
      expect(script_class.exists?('sub\\inner')).to be_nil
    end
  end

  describe 'exact matching' do
    it 'does not prefix-match a longer script name' do
      touch('autostart.lic')
      touch('mapdupes.lic')
      expect(script_class.exists?('auto')).to be false
      expect(script_class.exists?('map')).to be false
    end

    it 'does not prefix-match a script in custom/<subdir>/' do
      touch('custom', 'owner-repo', 'autostart.lic')
      expect(script_class.exists?('auto')).to be false
    end

    it 'follows the filesystem for case' do
      touch('Upper.lic')
      expect(script_class.exists?('Upper')).to be true
      # Windows and macOS ignore case, so a differently-cased name resolves there.
      skip 'case-insensitive filesystem' if File.exist?(File.join(@dir, 'upper.lic'))
      expect(script_class.exists?('upper')).to be false
    end

    it 'returns false for an empty name even when scripts are installed' do
      touch('anything.lic')
      expect(script_class.exists?('')).to be false
    end

    it 'returns false for nil instead of raising' do
      touch('anything.lic')
      expect(script_class.exists?(nil)).to be false
    end
  end

  describe 'Script.startable_as?' do
    it 'refuses Play in UberSuite when only its .lich file is installed' do
      require_relative '../../../lib/common/ubersuite_play'
      touch('custom', 'owner-repo', 'ubersuite_webui_frontend.lich')

      expect(Lich::Common::UberSuitePlay.preflight(presentation_enabled: -> { true })).to include('not installed')

      touch('custom', 'owner-repo', 'ubersuite_webui_frontend.lic')
      expect(Lich::Common::UberSuitePlay.preflight(presentation_enabled: -> { true })).to be_nil
    end

    it 'is true for a supported script in custom/<subdir>/' do
      touch('custom', 'owner-repo', 'moonwatch.lic')
      expect(script_class.startable_as?('moonwatch')).to be true
    end

    it 'is false for a .lich-only script, which Script.start cannot launch' do
      touch('custom', 'owner-repo', 'moonwatch.lich')
      expect(script_class.exists?('moonwatch')).to be true
      expect(script_class.startable_as?('moonwatch')).to be false
    end

    it 'is false for a prefix-only match with a different registered name' do
      touch('moonwatch2.lic')
      expect(script_class.startable_as?('moonwatch')).to be false
      expect(script_class.startable_as?('moonwatch2')).to be true
    end

    it 'matches case the way the launcher does' do
      touch('Moonwatch.lic')
      expect(script_class.startable_as?('moonwatch')).to be true
    end

    it 'returns false for nil and an empty name' do
      touch('moonwatch.lic')
      expect(script_class.startable_as?(nil)).to be false
      expect(script_class.startable_as?('')).to be false
    end
  end

  it 'does not raise when custom/ holds a plain file' do
    touch('custom', 'file-not-dir')
    expect(script_class.exists?('ghost')).to be false
  end
end
