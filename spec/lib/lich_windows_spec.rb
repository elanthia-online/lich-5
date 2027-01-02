# frozen_string_literal: true

require 'rspec'
require 'open3'
require 'json'
require 'rbconfig'

# Lich.windows? replaces the defined?(Win32) checks (issue #2388). These run
# the real lib/lich.rb in a child process, as the other lib/lich.rb specs do,
# so its stubs and class variables stay out of the suite.
RSpec.describe 'Lich.windows?' do
  def run_lich(script, *args)
    harness = <<~RUBY
      require 'json'
      LICH_VERSION = 'test'
      require ARGV.shift
      #{script}
    RUBY
    stdout, stderr, status = Open3.capture3(
      RbConfig.ruby, '-e', harness, File.expand_path('../../lib/lich.rb', __dir__), *args
    )
    expect(status.success?).to be(true), stderr
    JSON.parse(stdout.lines.last)
  end

  describe 'platform classification' do
    platforms = {
      'x64-mingw-ucrt'     => true,
      'x64-mingw32'        => true,
      'i386-mingw32'       => true,
      'x64-mswin64_140'    => true,
      'x86_64-cygwin'      => true,
      'arm64-darwin27'     => false,
      'x86_64-darwin21'    => false,
      'universal-darwin24' => false,
      'x86_64-linux'       => false,
      'aarch64-linux-musl' => false,
      'java'               => false
    }

    it 'classifies each platform string as the init.rb Win32 guard always did' do
      result = run_lich(<<~'RUBY', JSON.generate(platforms.keys))
        names = JSON.parse(ARGV[0])
        old_guard = ->(p) { !!((p =~ /mingw|win/i) and (p !~ /darwin/i)) }
        puts JSON.generate(names.to_h { |p| [p, [Lich.windows?(p), old_guard.call(p)]] })
      RUBY

      platforms.each do |platform, windows|
        expect(result.fetch(platform)).to eq([windows, windows]), platform
      end
    end

    it 'classifies RUBY_PLATFORM when no platform is given' do
      result = run_lich(<<~'RUBY')
        puts JSON.generate([Lich.windows?, !!((RUBY_PLATFORM =~ /mingw|win/i) and (RUBY_PLATFORM !~ /darwin/i))])
      RUBY

      expect(result.first).to eq(result.last)
    end

    it 'is true on a native Windows host', if: Gem.win_platform? do
      expect(run_lich('puts JSON.generate([Lich.windows?])')).to eq([true])
    end

    it 'is false on this non-Windows host', unless: Gem.win_platform? do
      expect(run_lich('puts JSON.generate([Lich.windows?])')).to eq([false])
    end
  end

  # Off Windows, ::Win32 can still exist: requiring win32/registry (or any
  # gem under Win32::) defines it. None of these may then reach for the
  # Lich 4 bindings, which that ::Win32 does not have.
  describe 'off Windows with ::Win32 defined by something else' do
    let(:result) do
      run_lich(<<~'RUBY')
        module Win32
          module Registry; end
        end
        def Lich.windows?(*) = false
        def Lich.log(*); end
        outcome = lambda do |&blk|
          blk.call.inspect
        rescue StandardError => e
          "#{e.class}: #{e.message}"
        end
        puts JSON.generate(
          'msgbox'             => outcome.call { Lich.msgbox(message: 'hello') },
          'get_simu_launcher'  => outcome.call { Lich.get_simu_launcher },
          'link_to_sge'        => outcome.call { Lich.link_to_sge },
          'unlink_from_sge'    => outcome.call { Lich.unlink_from_sge },
          'link_to_sal'        => outcome.call { Lich.link_to_sal },
          'unlink_from_sal'    => outcome.call { Lich.unlink_from_sal },
          'find_hosts_file'    => outcome.call { Lich.find_hosts_file }
        )
      RUBY
    end

    it 'shows no native message box' do
      expect(result['msgbox']).to eq('nil')
    end

    it 'finds no SGE launcher' do
      expect(result['get_simu_launcher']).to eq('nil')
    end

    %w[link_to_sge unlink_from_sge link_to_sal unlink_from_sal].each do |method|
      it "reports #{method} as failed instead of calling the Lich 4 bindings" do
        expect(result[method]).to eq('false')
      end
    end

    it 'looks for the hosts file in the POSIX locations' do
      expected = ['/etc/hosts', '/private/etc/hosts'].find { |path| File.exist?(path) } || false
      expect(result['find_hosts_file']).to eq(expected.inspect)
    end
  end
end
