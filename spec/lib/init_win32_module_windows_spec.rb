# frozen_string_literal: true

require 'rspec'
require 'open3'
require 'json'
require 'rbconfig'

# The Lich 4 Win32 module in lib/init.rb binds kernel32, user32, advapi32 and
# shell32 through Fiddle, so only native Windows can load it. init.rb runs top
# to bottom on load, so the child process lifts the real module out of the
# file and evaluates it on its own. Runs in the Windows File Handoff workflow.
RSpec.describe 'the Win32 module in init.rb on native Windows', if: Gem.win_platform? do
  let(:harness) do
    <<~'RUBY'
      require 'json'
      require 'fiddle'
      require 'fiddle/import'
      LICH_VERSION = 'test'
      source = File.read(ARGV[0])
      block = source[/^  module Win32\n.*?^  end\n/m] || abort("could not extract the Win32 module from #{ARGV[0]}")
      TOPLEVEL_BINDING.eval(block, ARGV[0])
      puts JSON.generate(
        admin: Win32.admin?,
        is_xp: Win32.respond_to?(:isXP?),
        get_version_ex: Win32.respond_to?(:GetVersionEx),
        kernel32_get_version_ex: Win32::Kernel32.respond_to?(:GetVersionEx)
      )
    RUBY
  end

  let(:result) do
    stdout, stderr, status = Open3.capture3(
      RbConfig.ruby, '-e', harness, File.expand_path('../../lib/init.rb', __dir__)
    )
    expect(status.success?).to be(true), stderr
    JSON.parse(stdout.lines.last)
  end

  it 'answers admin? from the process token alone' do
    expect(result['admin']).to be(true).or be(false)
  end

  it 'no longer defines the Windows XP helpers' do
    expect(result).to include('is_xp' => false, 'get_version_ex' => false, 'kernel32_get_version_ex' => false)
  end
end
