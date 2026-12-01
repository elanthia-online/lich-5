# frozen_string_literal: true

require 'digest'
require 'json'
require 'open3'
require 'stringio'
require 'rbconfig'
require 'tmpdir'
require 'fileutils'
require_relative '../../lib/accepted_gem_policy'

RSpec.describe Lich::AcceptedGemPolicy do
  let(:installed) { {} }
  let(:active) { {} }
  let(:unit) do
    { 'id' => 'sqlite3', 'members' => ['sqlite3'], 'install_order' => ['sqlite3'],
      'packages' => [{ 'name' => 'sqlite3', 'version' => '2.10.2', 'filename' => 'sqlite3-2.10.2.gem', 'sha256' => "sha256:#{'a' * 64}" }] }
  end
  let(:target) { { 'platform' => Gem::Platform.local.to_s, 'units' => [unit], 'contract' => { 'ruby_inventory' => { 'gems' => {} } } } }
  let(:plan) { Lich::DependencyRecovery::Plan.new(units: [unit], target: target) }
  let(:recovery) { instance_double(Lich::DependencyRecovery, policy_plan: plan) }
  let(:dependencies) { [Gem::Dependency.new('sqlite3')] }
  subject(:policy) { described_class.new(recovery: recovery, find_specs: ->(name) { installed.fetch(name, []) }, loaded_specs: active, ruby_version: '4.0.9') }

  def spec(name, version, dependencies = {})
    result = Gem::Specification.new do |item|
      item.name = name
      item.version = version
      dependencies.each { |child, requirement| item.add_runtime_dependency(child, requirement) }
    end
    activated = active
    result.define_singleton_method(:activate) { activated[name] = self; true }
    result
  end

  it 'requires an upgrade when only the older sqlite3 is installed' do
    installed['sqlite3'] = [spec('sqlite3', '2.10.1')]
    expect(policy.check(dependencies).needed).to eq(['sqlite3'])
    expect(active).to be_empty
  end

  it 'selects and activates the accepted sqlite3 when old and fixed copies coexist' do
    installed['sqlite3'] = [spec('sqlite3', '2.10.1'), spec('sqlite3', '2.10.2')]
    check = policy.check(dependencies)
    expect(check.needed).to be_empty
    policy.activate!(check)
    expect(active.fetch('sqlite3').version.to_s).to eq('2.10.2')
  end

  it 'requires a restart when the old sqlite3 is already active even if the fixed copy is installed' do
    old = spec('sqlite3', '2.10.1')
    installed['sqlite3'] = [old, spec('sqlite3', '2.10.2')]
    active['sqlite3'] = old
    check = policy.check(dependencies)
    expect(check.needed).to eq(['sqlite3'])
    expect { policy.activate!(check) }.to raise_error(described_class::Error, /require a restart/)
    expect(active.fetch('sqlite3')).to equal(old)
  end

  it 'accepts an eligible newer installation without downgrading it' do
    installed['sqlite3'] = [spec('sqlite3', '2.10.2'), spec('sqlite3', '2.10.3')]
    check = policy.check(dependencies)
    expect(check.needed).to be_empty
    policy.activate!(check)
    expect(active.fetch('sqlite3').version.to_s).to eq('2.10.3')
  end

  it 'retains an already active accepted newer version' do
    newer = spec('sqlite3', '2.10.3')
    installed['sqlite3'] = [spec('sqlite3', '2.10.2'), newer, spec('sqlite3', '2.10.4')]
    active['sqlite3'] = newer
    policy.activate!(policy.check(dependencies))
    expect(active.fetch('sqlite3').version.to_s).to eq('2.10.3')
  end

  it 'detects a missing closure member even if the selected root is present' do
    installed['sqlite3'] = [spec('sqlite3', '2.10.2', 'closure' => '>= 1')]
    unit['members'] << 'closure'
    unit['packages'] << { 'name' => 'closure', 'version' => '1.0', 'filename' => 'closure-1.0.gem', 'sha256' => "sha256:#{'b' * 64}" }
    unit['install_order'].unshift('closure')
    check = policy.check(dependencies)
    expect(check.needed).to eq(['closure'])
    expect(check.plan.units).to eq([unit])
    expect(active).to be_empty
  end

  it 'reports an absent unlisted installed transitive as local damage and accepts its restoration' do
    installed['sqlite3'] = [spec('sqlite3', '2.10.2', 'local-child' => '>= 1')]
    expect(recovery).not_to receive(:recover)
    expect { policy.check(dependencies) }.to raise_error(described_class::LocalInstallationError, /local-child is missing/) do |error|
      expect(error).not_to be_a(described_class::PolicyError)
    end
    expect(active).to be_empty
    installed['local-child'] = [spec('local-child', '1.0')]
    check = policy.check(dependencies)
    expect(check.needed).to be_empty
    policy.activate!(check)
    expect(active.keys).to contain_exactly('local-child', 'sqlite3')
  end

  it 'retains policy classification for an installed transitive that conflicts with requirements' do
    installed['sqlite3'] = [spec('sqlite3', '2.10.2', 'local-child' => '>= 2')]
    installed['local-child'] = [spec('local-child', '1.0')]
    expect { policy.check(dependencies) }.to raise_error(described_class::PolicyError)
    expect(active).to be_empty
  end

  it 'retains policy classification when the accepted floor conflicts with the client requirement' do
    installed['sqlite3'] = [spec('sqlite3', '2.10.2')]
    expect { policy.check([Gem::Dependency.new('sqlite3', '< 2')]) }.to raise_error(described_class::PolicyError)
    expect(active).to be_empty
  end

  it 'honors installed dependency requirements while selecting newer versions' do
    unit['members'] << 'closure'
    unit['packages'] << { 'name' => 'closure', 'version' => '1.0', 'filename' => 'closure-1.0.gem', 'sha256' => "sha256:#{'b' * 64}" }
    installed['sqlite3'] = [spec('sqlite3', '2.10.2', 'closure' => '= 1.0'), spec('sqlite3', '2.10.3', 'closure' => '= 2.0')]
    installed['closure'] = [spec('closure', '1.0'), spec('closure', '2.0')]
    policy.activate!(policy.check(dependencies))
    expect(active.transform_values { |item| item.version.to_s }).to eq('closure' => '2.0', 'sqlite3' => '2.10.3')
  end

  it 'does not fetch an artifact when policy acquisition fails' do
    allow(recovery).to receive(:policy_plan).and_return(Lich::DependencyRecovery::Plan.new(units: [], error: 'service unavailable'))
    expect(recovery).not_to receive(:recover)
    expect { policy.check(dependencies) }.to raise_error(described_class::Error, /service unavailable/)
  end

  it 'reports a policy without this runtime as unsupported rather than as a policy failure' do
    allow(recovery).to receive(:policy_plan).and_return(
      Lich::DependencyRecovery::Plan.new(units: [], error: 'manifest has no target for Ruby 4.0 on aarch64-mingw-ucrt', error_kind: :unsupported_runtime)
    )
    expect { policy.check(dependencies) }.to raise_error(described_class::UnsupportedRuntimeError, /no target/) { |error|
      expect(error).not_to be_a(described_class::PolicyError)
    }
  end

  it 'keeps an otherwise invalid policy an InvalidPolicyError' do
    allow(recovery).to receive(:policy_plan).and_return(Lich::DependencyRecovery::Plan.new(units: [], error: 'duplicate targets', error_kind: :invalid))
    expect { policy.check(dependencies) }.to raise_error(described_class::InvalidPolicyError)
  end

  it 'requires declared roots to be covered by accepted policy or supplied RubyInstaller gems' do
    plan.units = []
    expect { policy.check(dependencies) }.to raise_error(described_class::Error, /does not cover/)
  end

  it 'checks the actual supplied gem against the Gemfile requirement' do
    plan.units = []
    target['contract']['ruby_inventory']['gems']['json'] = { 'version' => '3.1' }
    installed['json'] = [spec('json', '2.0')]
    expect { policy.check([Gem::Dependency.new('json', '>= 3')]) }.to raise_error(described_class::RubyInventoryFloorError, /json installed 2.0, floor 3.1, Gemfile requires >= 3/)
  end

  it 'enforces the supplied inventory floor even with an unrestricted Gemfile root' do
    plan.units = []
    target['contract']['ruby_inventory']['gems']['json'] = { 'version' => '3.1' }
    installed['json'] = [spec('json', '3.0')]
    expect { policy.check([Gem::Dependency.new('json')]) }.to raise_error(described_class::RubyInventoryFloorError, /json installed 3.0, floor 3.1\b/)
  end

  it 'names every gem below its floor and the Ruby Ruby4Lich5 ships' do
    plan.units = []
    target['contract']['ruby_inventory']['ruby_version'] = '4.0.9'
    target['contract']['ruby_inventory']['gems']['json'] = { 'version' => '3.1' }
    target['contract']['ruby_inventory']['gems']['psych'] = { 'version' => '5.2' }
    installed['json'] = [spec('json', '3.0')]
    installed['psych'] = []
    active['json'] = spec('json', '3.0')
    expect { policy.check([Gem::Dependency.new('json'), Gem::Dependency.new('psych')]) }.to raise_error(described_class::RubyInventoryFloorError) { |error|
      expect(error).to be_a(described_class::LocalInstallationError)
      expect(error.ruby_version).to eq('4.0.9')
      expect(error.gems.map { |entry| entry.values_at(:name, :floor, :active) }).to eq([['json', Gem::Version.new('3.1'), Gem::Version.new('3.0')], ['psych', Gem::Version.new('5.2'), nil]])
      expect(error.message).to include('json installed 3.0, active 3.0, floor 3.1', 'psych not installed, floor 5.2', 'Ruby4Lich5, which currently ships Ruby 4.0.9')
      expect(error.message).not_to include('measured')
    }
  end

  describe described_class::RubyInventoryFloorError do
    let(:gems) { [{ name: 'openssl', floor: Gem::Version.new('4.0.0'), installed: [Gem::Version.new('3.9')], active: nil, requirement: Gem::Requirement.default }] }

    it 'tells a Ruby older than the shipped one to install Ruby4Lich5' do
      error = described_class.new(gems, '4.0.9', running_ruby: '4.0.5')
      expect(error.remedy).to eq('Install Ruby4Lich5, which currently ships Ruby 4.0.9')
      expect(error.message).to end_with('. Install Ruby4Lich5, which currently ships Ruby 4.0.9.')
    end

    it 'tells the shipped Ruby or a newer one to reinstall, since its install is damaged or downgraded' do
      %w[4.0.9 4.0.10].each do |running|
        expect(described_class.new(gems, '4.0.9', running_ruby: running).remedy).to eq('Reinstall Ruby4Lich5, which currently ships Ruby 4.0.9')
      end
    end

    it 'says only to reinstall when the inventory names no Ruby' do
      expect(described_class.new(gems, nil, running_ruby: '4.0.9').remedy).to eq('Reinstall Ruby4Lich5')
    end
  end

  it 'accepts and activates a supplied version at or above its inventory floor' do
    plan.units = []
    target['contract']['ruby_inventory']['gems']['json'] = { 'version' => '3.1' }
    installed['json'] = [spec('json', '3.0'), spec('json', '3.2')]
    policy.activate!(policy.check([Gem::Dependency.new('json')]))
    expect(active.fetch('json').version.to_s).to eq('3.2')
  end

  it 'rejects an unapproved root following a valid supplied root' do
    plan.units = []
    target['contract']['ruby_inventory']['gems']['json'] = { 'version' => '3.1' }
    installed['json'] = [spec('json', '3.1')]
    installed['unapproved'] = [spec('unapproved', '9.0')]
    expect { policy.check([Gem::Dependency.new('json'), Gem::Dependency.new('unapproved')]) }
      .to raise_error(described_class::Error, /does not cover.*unapproved/)
  end

  it 'rejects conflicting package identities across selected units' do
    plan.units << unit.merge('id' => 'other', 'packages' => [unit['packages'].first.merge('version' => '2.10.1')])
    expect { policy.check(dependencies) }.to raise_error(described_class::Error, /conflicting accepted package/)
  end

  it 'detects failed activation instead of assuming the installed version is in use' do
    candidate = spec('sqlite3', '2.10.2')
    candidate.define_singleton_method(:activate) { true }
    installed['sqlite3'] = [candidate]
    expect { policy.activate!(policy.check(dependencies)) }.to raise_error(described_class::Error, /activated a different version/)
  end
  it 'detects old loaded code and activates the accepted version after a fresh start with real RubyGems' do
    Dir.mktmpdir('accepted-gem-policy') do |home|
      FileUtils.mkdir_p(File.join(home, 'specifications'))
      %w[1.0 2.0].each do |version|
        specification = Gem::Specification.new do |item|
          item.name = 'policy_fixture'
          item.version = version
          item.summary = 'Offline activation fixture'
          item.files = ['lib/policy_fixture.rb']
        end
        folder = File.join(home, 'gems', specification.full_name, 'lib')
        FileUtils.mkdir_p(folder)
        File.write(File.join(folder, 'policy_fixture.rb'), "POLICY_FIXTURE_VERSION = #{version.inspect}\n")
        File.write(File.join(home, 'specifications', "#{specification.full_name}.gemspec"), specification.to_ruby)
      end
      program = <<~'RUBY'
        abort 'dependency environment leaked' if ENV['BUNDLER_SETUP'] || ENV['RUBYGEMS_GEMDEPS']
        require ARGV.shift
        home = ARGV.shift
        mode = ARGV.shift
        Gem.use_paths(home, [home])
        Gem::Specification.reset
        unit = { 'members' => ['policy_fixture'], 'packages' => [
          { 'name' => 'policy_fixture', 'version' => '2.0', 'filename' => 'policy_fixture-2.0.gem', 'sha256' => 'a' * 64 }
        ] }
        plan = Lich::DependencyRecovery::Plan.new(units: [unit], target: { 'platform' => Gem::Platform.local.to_s })
        recovery = Object.new
        recovery.define_singleton_method(:policy_plan) { |_| plan }
        policy = Lich::AcceptedGemPolicy.new(recovery: recovery)
        if mode == 'old'
          gem 'policy_fixture', '= 1.0'
          require 'policy_fixture'
          check = policy.check([Gem::Dependency.new('policy_fixture')])
          abort 'loaded old code bypassed policy' unless check.needed == ['policy_fixture'] && POLICY_FIXTURE_VERSION == '1.0'
          puts 'restart-required'
          exit
        end
        policy.activate!(policy.check([Gem::Dependency.new('policy_fixture')]))
        require 'policy_fixture'
        abort 'incorrect selected gem' unless POLICY_FIXTURE_VERSION == '2.0' && Gem.loaded_specs.fetch('policy_fixture').version.to_s == '2.0'
        puts POLICY_FIXTURE_VERSION
      RUBY
      poison = File.join(home, 'must-not-load.rb')
      File.write(poison, "raise 'ambient dependency setup executed'\n")
      original = ENV.to_h.slice('BUNDLER_SETUP', 'RUBYGEMS_GEMDEPS')
      ENV['BUNDLER_SETUP'] = poison
      ENV['RUBYGEMS_GEMDEPS'] = poison
      { 'old' => 'restart-required', 'fresh' => '2.0' }.each do |mode, expected|
        stdout, stderr, status = Open3.capture3(
          { 'GEM_HOME' => home, 'GEM_PATH' => home, 'RUBYOPT' => nil, 'RUBYLIB' => nil,
            'BUNDLER_SETUP' => nil, 'RUBYGEMS_GEMDEPS' => nil },
          RbConfig.ruby, '-e', program, File.expand_path('../../lib/accepted_gem_policy.rb', __dir__), home, mode
        )
        expect(status.success?).to be(true), stderr
        expect(stdout.strip).to eq(expected)
      end
    ensure
      original&.each { |name, value| ENV[name] = value }
      %w[BUNDLER_SETUP RUBYGEMS_GEMDEPS].each { |name| ENV.delete(name) unless original&.key?(name) }
    end
  end

  context 'with a plan from the saved manifest' do
    let(:plan) do
      Lich::DependencyRecovery::Plan.new(units: [unit], target: target, source: :cached, fetched_at: '2026-11-30T12:00:00Z',
                                         acquisition_error: 'OpenURI::HTTPError: 618 jwt:expired')
    end

    it 'checks and activates exactly as with a fetched plan, and exposes the saved plan' do
      installed['sqlite3'] = [spec('sqlite3', '2.10.1'), spec('sqlite3', '2.10.2')]
      check = policy.check(dependencies)
      expect(check.needed).to be_empty
      expect(policy.cached_plan).to be(plan)
      policy.activate!(check)
      expect(active.fetch('sqlite3').version.to_s).to eq('2.10.2')
    end

    it 'raises an acquisition failure instead of planning a repair it cannot download' do
      installed['sqlite3'] = [spec('sqlite3', '2.10.1')]
      expect { policy.check(dependencies) }.to raise_error(described_class::AcquisitionError, /618 jwt:expired.*2026-11-30T12:00:00Z.*repair/)
      expect(policy.cached_plan).to be(plan)
    end
  end

  it 'reports no saved plan after a check of a fetched plan' do
    installed['sqlite3'] = [spec('sqlite3', '2.10.2')]
    policy.check(dependencies)
    expect(policy.cached_plan).to be_nil
  end

  it 'preserves an acquisition failure category from the actual policy reader' do
    reader = Lich::DependencyRecovery.new(http_get: ->(_url) { raise SocketError, 'fixture offline' }, sleeper: ->(_) {})
    actual = described_class.new(recovery: reader, find_specs: ->(_name) { [spec('sqlite3', '2.10.2')] }, loaded_specs: {})
    expect(reader).not_to receive(:recover)
    expect { actual.check(dependencies) }.to raise_error(described_class::AcquisitionError, /fixture offline/)
  end

  it 'checks against the copy an earlier start saved when the actual reader cannot fetch the manifest' do
    Dir.mktmpdir('lich-policy-cache') do |dir|
      body = 'sqlite3 gem'
      artifact = { 'url' => 'https://example.test/sqlite3.gem', 'filename' => 'sqlite3-2.10.2.gem',
                   'sha256' => "sha256:#{Digest::SHA256.hexdigest(body)}", 'archive' => 'gem' }
      served = { 'ruby_abi' => RUBY_VERSION.split('.').first(2).join('.'), 'platform' => Gem::Platform.local.to_s,
                 'units' => [unit.merge('artifact' => artifact)] }
      manifest = JSON.generate('schema' => 1, 'targets' => [served])
      online = true
      reader = Lich::DependencyRecovery.new(
        manifest_cache_path: File.join(dir, Lich::DependencyRecovery::MANIFEST_CACHE_FILENAME), sleeper: ->(_) {},
        http_get: ->(_url) { online ? manifest : raise(OpenURI::HTTPError.new('618 jwt:expired', StringIO.new)) }
      )
      installed['sqlite3'] = [spec('sqlite3', '2.10.2')]
      first = described_class.new(recovery: reader, find_specs: ->(name) { installed.fetch(name, []) }, loaded_specs: {})
      accepted = first.check(dependencies)
      expect(accepted.needed).to be_empty
      expect(first.cached_plan).to be_nil
      reader.save_accepted_manifest(accepted.plan) # as GemCheck does after activation

      online = false
      second = described_class.new(recovery: reader, find_specs: ->(name) { installed.fetch(name, []) }, loaded_specs: {})
      expect(second.check(dependencies).needed).to be_empty
      expect(second.cached_plan.acquisition_error).to include('618 jwt:expired')

      installed['sqlite3'] = [spec('sqlite3', '2.10.1')]
      expect { second.check(dependencies) }.to raise_error(described_class::AcquisitionError, /needs a gem repair/)
    end
  end

  it 'preserves a malformed-policy failure category from the actual reader' do
    reader = Lich::DependencyRecovery.new(http_get: ->(_url) { '{invalid' })
    actual = described_class.new(recovery: reader)
    expect { actual.check(dependencies) }.to raise_error(described_class::InvalidPolicyError)
  end

  it 'classifies malformed RubyInstaller inventory as policy failure rather than missing gems' do
    target['contract']['ruby_inventory']['gems'] = ['invalid']
    expect { policy.check(dependencies) }.to raise_error(described_class::InvalidPolicyError, /inventory is malformed/)
  end

  context 'with a native package built for this runtime platform' do
    # The manifest supplies prebuilt gems for the runtime platform (R4L5's
    # x64-mingw-ucrt builds). A gem the user compiled with `gem install` or
    # `gem update` has the generic "ruby" platform instead.
    let(:local) { Gem::Platform.local.to_s }
    let(:glib_package) { { 'name' => 'glib2', 'version' => '4.3.9', 'filename' => "glib2-4.3.9-#{local}.gem", 'sha256' => "sha256:#{'e' * 64}" } }
    let(:gtk_package) { { 'name' => 'gtk3', 'version' => '4.3.9', 'filename' => "gtk3-4.3.9-#{local}.gem", 'sha256' => "sha256:#{'f' * 64}" } }
    let(:gtk_unit) do
      { 'id' => 'gtk3-runtime', 'members' => %w[glib2 gtk3], 'install_order' => %w[glib2 gtk3], 'packages' => [glib_package, gtk_package] }
    end
    let(:dependencies) { [Gem::Dependency.new('gtk3')] }

    before { plan.units = [gtk_unit] }

    def accepted_build(name, version, dependencies = {})
      spec(name, version, dependencies).tap { |item| item.platform = Gem::Platform.local }
    end

    def self_built(name, version, dependencies = {}, extension_built: true)
      spec(name, version, dependencies).tap do |item|
        item.extensions = ['ext/extconf.rb']
        item.define_singleton_method(:missing_extensions?) { !extension_built }
      end
    end

    def stack(version, build)
      { 'glib2' => [send(build, 'glib2', version)], 'gtk3' => [send(build, 'gtk3', version, { 'glib2' => "= #{version}" })] }
    end

    it 'accepts the accepted build itself' do
      installed.merge!(stack('4.3.9', :accepted_build))
      check = policy.check(dependencies)
      expect(check.needed).to be_empty
      policy.activate!(check)
      expect(active.transform_values { |item| [item.version.to_s, item.platform.to_s] })
        .to eq('glib2' => ['4.3.9', local], 'gtk3' => ['4.3.9', local])
    end

    it 'keeps a newer self-built stack instead of repairing it down to the accepted builds' do
      installed.merge!(stack('4.4.0', :self_built))
      expect(recovery).not_to receive(:recover)
      check = policy.check(dependencies)
      expect(check.needed).to be_empty
      expect(check.recommended).to eq([])
      policy.activate!(check)
      expect(active.transform_values { |item| [item.version.to_s, item.platform.to_s] })
        .to eq('glib2' => %w[4.4.0 ruby], 'gtk3' => %w[4.4.0 ruby])
    end

    it 'prefers the newer self-built stack when the accepted builds are installed beside it' do
      installed.merge!(stack('4.3.9', :accepted_build)) { |_name, accepted, newer| accepted + newer }
      installed.merge!(stack('4.4.0', :self_built)) { |_name, accepted, newer| accepted + newer }
      policy.activate!(policy.check(dependencies))
      expect(active.transform_values { |item| item.version.to_s }).to eq('glib2' => '4.4.0', 'gtk3' => '4.4.0')
    end

    it 'still repairs a self-built gem at the accepted version, since the accepted build is patched' do
      installed.merge!(stack('4.3.9', :self_built))
      check = policy.check(dependencies)
      expect(check.needed).to contain_exactly('glib2', 'gtk3')
      expect(check.plan.units).to eq([gtk_unit])
    end

    it 'never mixes a newer self-built gtk3 with an accepted glib2 it cannot use' do
      installed['glib2'] = [accepted_build('glib2', '4.3.9')]
      installed['gtk3'] = [accepted_build('gtk3', '4.3.9', { 'glib2' => '= 4.3.9' }), self_built('gtk3', '4.4.0', { 'glib2' => '= 4.4.0' })]
      policy.activate!(policy.check(dependencies))
      expect(active.transform_values { |item| [item.version.to_s, item.platform.to_s] })
        .to eq('glib2' => ['4.3.9', local], 'gtk3' => ['4.3.9', local])
    end

    it 'repairs when a newer self-built gtk3 has no matching glib2 and no accepted build to fall back to' do
      installed['glib2'] = [accepted_build('glib2', '4.3.9')]
      installed['gtk3'] = [self_built('gtk3', '4.4.0', { 'glib2' => '= 4.4.0' })]
      check = policy.check(dependencies)
      expect(check.needed).to eq(['gtk3'])
      expect(check.plan.units).to eq([gtk_unit])
    end

    it 'keeps reporting a policy failure that self-built gems did not cause' do
      installed.merge!(stack('4.3.9', :accepted_build))
      expect { policy.check([Gem::Dependency.new('gtk3', '< 4')]) }.to raise_error(described_class::PolicyError)
    end

    it 'repairs a newer self-built gem whose native extension did not finish building' do
      installed.merge!(stack('4.4.0', :self_built))
      installed['gtk3'] = [self_built('gtk3', '4.4.0', { 'glib2' => '= 4.4.0' }, extension_built: false)]
      expect(policy.check(dependencies).needed).to eq(['gtk3'])
    end

    it 'repairs a newer build for a platform this runtime cannot load' do
      foreign = Gem::Platform.new(local.start_with?('x86_64') ? 'aarch64-linux' : 'x86_64-linux')
      installed.merge!(stack('4.4.0', :self_built))
      installed['gtk3'] = [spec('gtk3', '4.4.0', 'glib2' => '= 4.4.0').tap { |item| item.platform = foreign }]
      expect(policy.check(dependencies).needed).to eq(['gtk3'])
    end

    it 'does not restart for an already active newer self-built gem' do
      installed.merge!(stack('4.4.0', :self_built))
      active['glib2'] = installed['glib2'].first
      active['gtk3'] = installed['gtk3'].first
      check = policy.check(dependencies)
      expect(check.needed).to be_empty
      policy.activate!(check)
      expect(active.fetch('gtk3').version.to_s).to eq('4.4.0')
    end

    it 'restarts when a self-built gem at the accepted version is already active' do
      installed.merge!(stack('4.3.9', :accepted_build))
      active['gtk3'] = self_built('gtk3', '4.3.9', { 'glib2' => '= 4.3.9' })
      installed['gtk3'] << active['gtk3']
      expect(policy.check(dependencies).needed).to eq(['gtk3'])
    end

    it 'measures "newer" against the accepted version, not a lower minimum' do
      glib_package['minimum'] = '4.3.0'
      gtk_package['minimum'] = '4.3.0'
      installed.merge!(stack('4.3.5', :self_built))
      expect(policy.check(dependencies).needed).to contain_exactly('glib2', 'gtk3')
      installed.merge!(stack('4.3.5', :accepted_build))
      check = policy.check(dependencies)
      expect(check.needed).to be_empty
      expect(check.recommended).to contain_exactly('glib2', 'gtk3')
    end

    it 'starts on accepted builds between the minimum and the version when a newer self-built gtk3 has no matching glib2' do
      glib_package['minimum'] = '4.3.0'
      gtk_package['minimum'] = '4.3.0'
      installed['glib2'] = [accepted_build('glib2', '4.3.5')]
      installed['gtk3'] = [accepted_build('gtk3', '4.3.5', { 'glib2' => '= 4.3.5' }), self_built('gtk3', '4.4.0', { 'glib2' => '= 4.4.0' })]
      expect(recovery).not_to receive(:recover)
      check = policy.check(dependencies)
      expect(check.needed).to be_empty
      expect(check.recommended).to contain_exactly('glib2', 'gtk3')
      policy.activate!(check)
      expect(active.transform_values { |item| [item.version.to_s, item.platform.to_s] })
        .to eq('glib2' => ['4.3.5', local], 'gtk3' => ['4.3.5', local])
    end

    # The self-built pass and the accepted-only pass can each need a repair,
    # of different units: here the self-built pass keeps ox but turns the
    # gtk3 conflict into a GTK repair, while the accepted-only pass starts
    # on the accepted GTK stack and repairs only ox. Repairing ox alone is
    # what startup did before self-built gems were accepted, and the only
    # repair that does not lead to a second one on the next start.
    it 'repairs only the unit the accepted builds need when the self-built pass would repair a different one' do
      ox_unit = { 'id' => 'ox', 'members' => ['ox'], 'install_order' => ['ox'],
                  'packages' => [{ 'name' => 'ox', 'version' => '2.14.29', 'filename' => "ox-2.14.29-#{local}.gem", 'sha256' => "sha256:#{'3' * 64}" }] }
      plan.units = [gtk_unit, ox_unit]
      glib_package['minimum'] = '4.3.0'
      gtk_package['minimum'] = '4.3.0'
      installed['glib2'] = [accepted_build('glib2', '4.3.5')]
      installed['gtk3'] = [accepted_build('gtk3', '4.3.5', { 'glib2' => '= 4.3.5' }), self_built('gtk3', '4.4.0', { 'glib2' => '= 4.4.0' })]
      installed['ox'] = [self_built('ox', '2.14.30')]
      check = policy.check([Gem::Dependency.new('gtk3'), Gem::Dependency.new('ox')])
      expect(check.needed).to eq(['ox'])
      expect(check.plan.units.map { |item| item['id'] }).to eq(['ox'])
    end

    # A complete self-built stack resolves on its own, so a repair of
    # another unit leaves it alone: listing it as needed would only repair
    # it down to the accepted builds' units for nothing, as main did.
    it 'repairs only the other unit when a complete self-built stack is kept' do
      ox_unit = { 'id' => 'ox', 'members' => ['ox'], 'install_order' => ['ox'],
                  'packages' => [{ 'name' => 'ox', 'version' => '2.14.29', 'filename' => "ox-2.14.29-#{local}.gem", 'sha256' => "sha256:#{'3' * 64}" }] }
      plan.units = [gtk_unit, ox_unit]
      installed.merge!(stack('4.4.0', :self_built))
      installed['ox'] = [self_built('ox', '2.14.29')]
      check = policy.check([Gem::Dependency.new('gtk3'), Gem::Dependency.new('ox')])
      expect(check.needed).to eq(['ox'])
      expect(check.plan.units.map { |item| item['id'] }).to eq(['ox'])
      # After that repair the next start needs nothing, on the self-built stack.
      installed['ox'] << accepted_build('ox', '2.14.29')
      check = policy.check([Gem::Dependency.new('gtk3'), Gem::Dependency.new('ox')])
      expect(check.needed).to be_empty
      policy.activate!(check)
      expect(active.transform_values { |item| item.version.to_s }).to include('glib2' => '4.4.0', 'gtk3' => '4.4.0')
    end

    # A self-built glib2 resolves on its own, but not beside the accepted
    # gtk3, which pins glib2 exactly. Repairing ox alone would leave GTK
    # for a second repair on the next start, so both are repaired at once.
    it 'repairs both units at once when a self-built glib2 cannot work with the accepted gtk3' do
      ox_unit = { 'id' => 'ox', 'members' => ['ox'], 'install_order' => ['ox'],
                  'packages' => [{ 'name' => 'ox', 'version' => '2.14.29', 'filename' => "ox-2.14.29-#{local}.gem", 'sha256' => "sha256:#{'3' * 64}" }] }
      plan.units = [gtk_unit, ox_unit]
      installed['glib2'] = [self_built('glib2', '4.4.0')]
      installed['gtk3'] = [accepted_build('gtk3', '4.3.9', { 'glib2' => '= 4.3.9' })]
      installed['ox'] = [self_built('ox', '2.14.29')]
      check = policy.check([Gem::Dependency.new('gtk3'), Gem::Dependency.new('ox')])
      expect(check.plan.units.map { |item| item['id'] }).to contain_exactly('gtk3-runtime', 'ox')
    end

    # The reverse of the case above: the accepted GTK stack is below its
    # minimum, so both passes need a GTK repair, and the self-built gtk3
    # has no glib2 of its own. The accepted-only repair covers both units
    # at once; the self-built pass's GTK repair alone would leave ox for a
    # second repair.
    it 'repairs both units at once when the self-built stack is incomplete and the accepted stack is below its minimum' do
      ox_unit = { 'id' => 'ox', 'members' => ['ox'], 'install_order' => ['ox'],
                  'packages' => [{ 'name' => 'ox', 'version' => '2.14.29', 'filename' => "ox-2.14.29-#{local}.gem", 'sha256' => "sha256:#{'3' * 64}" }] }
      plan.units = [gtk_unit, ox_unit]
      glib_package['minimum'] = '4.3.0'
      gtk_package['minimum'] = '4.3.0'
      installed['glib2'] = [accepted_build('glib2', '4.2.0')]
      installed['gtk3'] = [accepted_build('gtk3', '4.2.0', { 'glib2' => '= 4.2.0' }), self_built('gtk3', '4.4.0', { 'glib2' => '= 4.4.0' })]
      installed['ox'] = [self_built('ox', '2.14.30')]
      check = policy.check([Gem::Dependency.new('gtk3'), Gem::Dependency.new('ox')])
      expect(check.plan.units.map { |item| item['id'] }).to contain_exactly('gtk3-runtime', 'ox')
    end

    context 'with cairo, which cairo-gobject does not pin exactly' do
      let(:cairo_package) { { 'name' => 'cairo', 'version' => '1.18.5', 'filename' => "cairo-1.18.5-#{local}.gem", 'sha256' => "sha256:#{'1' * 64}" } }
      let(:cairo_gobject_package) { { 'name' => 'cairo-gobject', 'version' => '4.3.9', 'filename' => "cairo-gobject-4.3.9-#{local}.gem", 'sha256' => "sha256:#{'2' * 64}" } }

      before do
        gtk_unit['members'] = %w[glib2 cairo cairo-gobject gtk3]
        gtk_unit['install_order'] = %w[glib2 cairo cairo-gobject gtk3]
        gtk_unit['packages'] = [glib_package, cairo_package, cairo_gobject_package, gtk_package]
      end

      # Ruby-GNOME's own dependencies: cairo-gobject requires `cairo >= 1.16.2`.
      def gnome_stack(version, build)
        { 'glib2'         => [send(build, 'glib2', version)],
          'cairo-gobject' => [send(build, 'cairo-gobject', version, { 'cairo' => '>= 1.16.2', 'glib2' => "= #{version}" })],
          'gtk3'          => [send(build, 'gtk3', version, { 'cairo-gobject' => "= #{version}", 'glib2' => "= #{version}" })] }
      end

      def platforms_of(specs)
        specs.transform_values { |item| [item.version.to_s, item.platform.to_s] }
      end

      it 'uses the accepted cairo, not a newer self-built one, next to the accepted cairo-gobject' do
        installed.merge!(gnome_stack('4.3.9', :accepted_build))
        installed['cairo'] = [accepted_build('cairo', '1.18.5'), self_built('cairo', '1.18.6')]
        expect(recovery).not_to receive(:recover)
        check = policy.check(dependencies)
        expect(check.needed).to be_empty
        policy.activate!(check)
        expect(platforms_of(active)).to eq('glib2' => ['4.3.9', local], 'cairo' => ['1.18.5', local],
                                           'cairo-gobject' => ['4.3.9', local], 'gtk3' => ['4.3.9', local])
      end

      it 'restarts when a newer self-built cairo is already active next to the accepted cairo-gobject' do
        installed.merge!(gnome_stack('4.3.9', :accepted_build))
        installed['cairo'] = [accepted_build('cairo', '1.18.5'), self_built('cairo', '1.18.6')]
        active['cairo'] = installed['cairo'].last
        expect(policy.check(dependencies).needed).to eq(['cairo'])
      end

      it 'repairs a newer self-built cairo when no accepted cairo is installed' do
        installed.merge!(gnome_stack('4.3.9', :accepted_build))
        installed['cairo'] = [self_built('cairo', '1.18.6')]
        check = policy.check(dependencies)
        expect(check.needed).to eq(['cairo'])
        expect(check.plan.units).to eq([gtk_unit])
      end

      it 'keeps a newer self-built Ruby-GNOME stack over the accepted cairo' do
        installed.merge!(gnome_stack('4.4.0', :self_built))
        installed['cairo'] = [accepted_build('cairo', '1.18.5')]
        check = policy.check(dependencies)
        expect(check.needed).to be_empty
        policy.activate!(check)
        expect(platforms_of(active)).to eq('glib2' => %w[4.4.0 ruby], 'cairo' => ['1.18.5', local],
                                           'cairo-gobject' => %w[4.4.0 ruby], 'gtk3' => %w[4.4.0 ruby])
      end
    end
  end

  context 'with a standalone native package' do
    let(:local) { Gem::Platform.local.to_s }
    let(:ox_unit) do
      { 'id' => 'ox', 'members' => ['ox'], 'install_order' => ['ox'],
        'packages' => [{ 'name' => 'ox', 'version' => '2.14.29', 'filename' => "ox-2.14.29-#{local}.gem", 'sha256' => "sha256:#{'3' * 64}" }] }
    end

    before { plan.units = [ox_unit] }

    it 'keeps a newer self-built copy, since no package of its unit depends on it' do
      ox = spec('ox', '2.14.30')
      installed['ox'] = [spec('ox', '2.14.29').tap { |item| item.platform = Gem::Platform.local }, ox]
      check = policy.check([Gem::Dependency.new('ox')])
      expect(check.needed).to be_empty
      policy.activate!(check)
      expect(active.fetch('ox')).to equal(ox)
    end

    context 'when the manifest marks it self_build_equivalent' do
      let(:package) { ox_unit.fetch('packages').first }

      def self_built_ox(version, extension_built: true)
        spec('ox', version).tap do |item|
          item.extensions = ['ext/extconf.rb']
          item.define_singleton_method(:missing_extensions?) { !extension_built }
        end
      end

      it 'keeps a self-built copy at the accepted version instead of repairing it' do
        package['self_build_equivalent'] = true
        ox = self_built_ox('2.14.29')
        installed['ox'] = [ox]
        expect(recovery).not_to receive(:recover)
        check = policy.check([Gem::Dependency.new('ox')])
        expect(check.needed).to be_empty
        policy.activate!(check)
        expect(active.fetch('ox')).to equal(ox)
      end

      it 'still repairs a same-version self-built copy without the flag, or with it false' do
        installed['ox'] = [self_built_ox('2.14.29')]
        [nil, false].each do |flag|
          flag.nil? ? package.delete('self_build_equivalent') : package['self_build_equivalent'] = flag
          expect(policy.check([Gem::Dependency.new('ox')]).needed).to eq(['ox'])
        end
      end

      it 'still repairs an older self-built copy, or one whose native extension did not build' do
        package['self_build_equivalent'] = true
        installed['ox'] = [self_built_ox('2.14.28')]
        expect(policy.check([Gem::Dependency.new('ox')]).needed).to eq(['ox'])
        installed['ox'] = [self_built_ox('2.14.29', extension_built: false)]
        expect(policy.check([Gem::Dependency.new('ox')]).needed).to eq(['ox'])
      end

      it 'does not restart for an already active same-version self-built copy' do
        package['self_build_equivalent'] = true
        ox = self_built_ox('2.14.29')
        installed['ox'] = [ox]
        active['ox'] = ox
        expect(policy.check([Gem::Dependency.new('ox')]).needed).to be_empty
      end

      it 'keeps the same-version self-built copy in the consistency pass when another unit needs repair' do
        package['self_build_equivalent'] = true
        sqlite = unit
        plan.units = [ox_unit, sqlite]
        installed['ox'] = [self_built_ox('2.14.29')]
        installed['sqlite3'] = [spec('sqlite3', '2.10.1')]
        check = policy.check([Gem::Dependency.new('ox'), Gem::Dependency.new('sqlite3')])
        expect(check.needed).to eq(['sqlite3'])
        expect(check.plan.units.map { |item| item['id'] }).to eq(['sqlite3'])
      end

      it 'conflicts when two units disagree on the flag for one package' do
        package['self_build_equivalent'] = true
        other = Marshal.load(Marshal.dump(ox_unit)).merge('id' => 'ox-copy')
        other.fetch('packages').first['self_build_equivalent'] = false
        plan.units = [ox_unit, other]
        installed['ox'] = [self_built_ox('2.14.29')]
        expect { policy.check([Gem::Dependency.new('ox')]) }.to raise_error(described_class::InvalidPolicyError, /conflicting accepted package identities for ox/)
      end

      it 'repairs a flagged same-version self-built copy whose own dependency cannot resolve, instead of stopping' do
        package['self_build_equivalent'] = true
        installed['ox'] = [self_built_ox('2.14.29').tap { |item| item.add_runtime_dependency('ox-missing-helper', '>= 1') }]
        expect(policy.check([Gem::Dependency.new('ox')]).needed).to eq(['ox'])
      end

      it 'treats one unit omitting the flag and another setting it false as the same package' do
        package.delete('self_build_equivalent')
        other = Marshal.load(Marshal.dump(ox_unit)).merge('id' => 'ox-copy')
        other.fetch('packages').first['self_build_equivalent'] = false
        plan.units = [ox_unit, other]
        installed['ox'] = [spec('ox', '2.14.29').tap { |item| item.platform = Gem::Platform.local }]
        expect(recovery).not_to receive(:recover)
        expect(policy.check([Gem::Dependency.new('ox')]).needed).to be_empty
      end
    end
  end

  context 'with a self_build_equivalent package another unit member depends on' do
    let(:local) { Gem::Platform.local.to_s }

    it 'never accepts a same-version self-built copy a unit member depends on loosely' do
      cairo = { 'name' => 'cairo', 'version' => '1.18.0', 'filename' => "cairo-1.18.0-#{local}.gem", 'sha256' => "sha256:#{'4' * 64}", 'self_build_equivalent' => true }
      gobject = { 'name' => 'cairo-gobject', 'version' => '4.3.9', 'filename' => "cairo-gobject-4.3.9-#{local}.gem", 'sha256' => "sha256:#{'5' * 64}" }
      plan.units = [{ 'id' => 'cairo', 'members' => %w[cairo cairo-gobject], 'install_order' => %w[cairo cairo-gobject], 'packages' => [cairo, gobject] }]
      installed['cairo'] = [spec('cairo', '1.18.0')]
      installed['cairo-gobject'] = [spec('cairo-gobject', '4.3.9', { 'cairo' => '>= 1.16.2' }).tap { |item| item.platform = Gem::Platform.local }]
      expect(policy.check([Gem::Dependency.new('cairo-gobject')]).needed).to eq(['cairo'])
    end

    it 'never accepts a same-version self-built copy a unit member pins exactly' do
      glib2 = { 'name' => 'glib2', 'version' => '4.3.9', 'filename' => "glib2-4.3.9-#{local}.gem", 'sha256' => "sha256:#{'6' * 64}", 'self_build_equivalent' => true }
      gtk3 = { 'name' => 'gtk3', 'version' => '4.3.9', 'filename' => "gtk3-4.3.9-#{local}.gem", 'sha256' => "sha256:#{'7' * 64}" }
      plan.units = [{ 'id' => 'gtk3', 'members' => %w[glib2 gtk3], 'install_order' => %w[glib2 gtk3], 'packages' => [glib2, gtk3] }]
      installed['glib2'] = [spec('glib2', '4.3.9').tap { |item| item.extensions = ['ext/glib2/extconf.rb'] }.tap { |item| item.define_singleton_method(:missing_extensions?) { false } }]
      installed['gtk3'] = [spec('gtk3', '4.3.9', { 'glib2' => '= 4.3.9' }).tap { |item| item.platform = Gem::Platform.local }]
      expect(policy.check([Gem::Dependency.new('gtk3')]).needed).to eq(['glib2'])
    end
  end

  context 'with a package minimum' do
    let(:sqlite3) { unit.fetch('packages').first }

    def redis_unit
      { 'id' => 'redis', 'members' => %w[redis redis-client], 'install_order' => %w[redis-client redis],
        'packages' => [{ 'name' => 'redis-client', 'version' => '0.26.0', 'minimum' => '0.25.0', 'filename' => 'redis-client-0.26.0.gem', 'sha256' => "sha256:#{'c' * 64}" },
                       { 'name' => 'redis', 'version' => '5.4.1', 'filename' => 'redis-5.4.1.gem', 'sha256' => "sha256:#{'d' * 64}" }] }
    end

    before { sqlite3['minimum'] = '2.10.1' }

    it 'requires a repair only below the minimum' do
      installed['sqlite3'] = [spec('sqlite3', '2.10.0')]
      check = policy.check(dependencies)
      expect(check.needed).to eq(['sqlite3'])
      expect(check.recommended).to eq([])
      expect(check.plan.units).to eq([unit])
    end

    it 'starts on an installed version at the minimum and reports the accepted version as recommended' do
      installed['sqlite3'] = [spec('sqlite3', '2.10.0'), spec('sqlite3', '2.10.1')]
      check = policy.check(dependencies)
      expect(check.needed).to be_empty
      expect(check.recommended).to eq(['sqlite3'])
      policy.activate!(check)
      expect(active.fetch('sqlite3').version.to_s).to eq('2.10.1')
    end

    it 'still activates the highest acceptable installed version, recommending nothing once the accepted one is present' do
      installed['sqlite3'] = [spec('sqlite3', '2.10.1'), spec('sqlite3', '2.10.2')]
      check = policy.check(dependencies)
      expect(check.recommended).to eq([])
      policy.activate!(check)
      expect(active.fetch('sqlite3').version.to_s).to eq('2.10.2')
    end

    it 'keeps an already active version between the minimum and the accepted version without a restart' do
      old = spec('sqlite3', '2.10.1')
      installed['sqlite3'] = [old, spec('sqlite3', '2.10.2')]
      active['sqlite3'] = old
      check = policy.check(dependencies)
      expect(check.needed).to be_empty
      expect(check.recommended).to eq(['sqlite3'])
      policy.activate!(check)
      expect(active.fetch('sqlite3')).to equal(old)
    end

    it 'still requires a restart when the active version is below the minimum' do
      old = spec('sqlite3', '2.10.0')
      installed['sqlite3'] = [old, spec('sqlite3', '2.10.2')]
      active['sqlite3'] = old
      expect(policy.check(dependencies).needed).to eq(['sqlite3'])
    end

    it 'repairs a recommended package together with a needed member of the same unit' do
      unit['members'] << 'closure'
      unit['packages'] << { 'name' => 'closure', 'version' => '1.0', 'filename' => 'closure-1.0.gem', 'sha256' => "sha256:#{'b' * 64}" }
      unit['install_order'].unshift('closure')
      installed['sqlite3'] = [spec('sqlite3', '2.10.1', 'closure' => '>= 1')]
      check = policy.check(dependencies)
      expect(check.needed).to eq(['closure'])
      expect(check.plan.units).to eq([unit])
      expect(check.plan.units.first.fetch('packages').map { |package| package.fetch('name') }).to include('sqlite3')
    end

    it 'repairs, instead of stopping, when an installed newer dependent needs more than a member minimum (review case B)' do
      plan.units = [unit, redis_unit]
      installed['sqlite3'] = [spec('sqlite3', '2.10.1')]
      installed['redis'] = [spec('redis', '5.5.0', 'redis-client' => '>= 0.26')]
      installed['redis-client'] = [spec('redis-client', '0.25.0')]
      check = policy.check([Gem::Dependency.new('redis'), Gem::Dependency.new('sqlite3')])
      expect(check.needed).to eq(['redis-client'])
      # Only the unit named by the failure is repaired; sqlite3 stays log-only.
      expect(check.plan.units.map { |item| item.fetch('id') }).to eq(['redis'])
      expect(active).to be_empty
    end

    it 'repairs a case B conflict with an active member below its version' do
      plan.units = [redis_unit]
      old = spec('redis-client', '0.25.0')
      installed['redis'] = [spec('redis', '5.5.0', 'redis-client' => '>= 0.26')]
      installed['redis-client'] = [old, spec('redis-client', '0.27.0')]
      active['redis-client'] = old
      check = policy.check([Gem::Dependency.new('redis')])
      expect(check.needed).to eq(['redis-client'])
      expect(check.plan.units.map { |item| item.fetch('id') }).to eq(['redis'])
    end

    it 'falls back to the accepted versions when an unlisted transitive rejects the minimum' do
      installed['sqlite3'] = [spec('sqlite3', '2.10.1', 'local-child' => '>= 2')]
      installed['local-child'] = [spec('local-child', '1.0')]
      check = policy.check(dependencies)
      expect(check.needed).to eq(['sqlite3'])
      expect(check.plan.units).to eq([unit])
    end

    it 'keeps local damage a LocalInstallationError' do
      installed['sqlite3'] = [spec('sqlite3', '2.10.2', 'local-child' => '>= 1')]
      expect { policy.check(dependencies) }.to raise_error(described_class::LocalInstallationError, /local-child is missing/)
    end

    it 'keeps a client requirement the accepted version cannot meet a PolicyError' do
      installed['sqlite3'] = [spec('sqlite3', '2.10.2')]
      expect { policy.check([Gem::Dependency.new('sqlite3', '< 2')]) }.to raise_error(described_class::PolicyError, /cannot satisfy/)
    end

    it 'rejects units that disagree on the minimum of a shared package' do
      plan.units << unit.merge('id' => 'other', 'packages' => [sqlite3.merge('minimum' => '2.10.0')])
      installed['sqlite3'] = [spec('sqlite3', '2.10.2')]
      expect { policy.check(dependencies) }.to raise_error(described_class::InvalidPolicyError, /conflicting accepted package/)
    end

    it 'treats an absent minimum and one equal to the version as the same package' do
      sqlite3.delete('minimum')
      plan.units << unit.merge('id' => 'other', 'packages' => [sqlite3.merge('minimum' => '2.10.2')])
      installed['sqlite3'] = [spec('sqlite3', '2.10.2')]
      expect(policy.check(dependencies).needed).to be_empty
    end

    it 'treats an absent minimum and one equal in value to the version as the same package' do
      sqlite3.delete('minimum')
      plan.units << unit.merge('id' => 'other', 'packages' => [sqlite3.merge('minimum' => '2.10.2.0')])
      installed['sqlite3'] = [spec('sqlite3', '2.10.2')]
      expect(policy.check(dependencies).needed).to be_empty
    end

    it 'still rejects an absent minimum against a lower one for the same package' do
      sqlite3.delete('minimum')
      plan.units << unit.merge('id' => 'other', 'packages' => [sqlite3.merge('minimum' => '2.10.1')])
      installed['sqlite3'] = [spec('sqlite3', '2.10.2')]
      expect { policy.check(dependencies) }.to raise_error(described_class::InvalidPolicyError, /conflicting accepted package identities for sqlite3/)
    end
  end

  it 'gives a minimum equal to the version exactly the strict results' do
    scenarios = [
      [[%w[sqlite3 2.10.1]], {}],
      [[%w[sqlite3 2.10.1], %w[sqlite3 2.10.2]], {}],
      [[%w[sqlite3 2.10.2], %w[sqlite3 2.10.3]], {}],
      [[%w[sqlite3 2.10.1], %w[sqlite3 2.10.2]], { 'sqlite3' => '2.10.1' }]
    ]
    scenarios.each do |versions, loaded|
      results = [nil, '2.10.2'].map do |minimum|
        package = unit.fetch('packages').first
        minimum ? package['minimum'] = minimum : package.delete('minimum')
        installed['sqlite3'] = versions.map { |name, version| spec(name, version) }
        active.clear
        loaded.each { |name, version| active[name] = installed.fetch(name).find { |item| item.version.to_s == version } }
        check = policy.check(dependencies)
        [check.needed, check.specs.map(&:full_name), check.plan.units.map { |item| item.fetch('id') }, check.recommended]
      end
      expect(results.last).to eq(results.first)
    end
  end

  context 'when validating a served self_build_equivalent flag' do
    let(:artifact) { { 'url' => 'https://example.invalid/sqlite3-2.10.2.gem', 'archive' => 'gem', 'filename' => 'sqlite3-2.10.2.gem', 'sha256' => "sha256:#{'a' * 64}" } }

    def served(flag)
      package = unit.fetch('packages').first.merge('self_build_equivalent' => flag)
      document = { 'schema' => 1, 'targets' => [{ 'ruby_abi' => RUBY_VERSION.split('.').first(2).join('.'), 'platform' => Gem::Platform.local.to_s,
                                                  'units' => [unit.merge('artifact' => artifact, 'packages' => [package])] }] }
      reader = Lich::DependencyRecovery.new(http_get: ->(_url) { JSON.generate(document) })
      described_class.new(recovery: reader, find_specs: ->(name) { installed.fetch(name, []) }, loaded_specs: active)
    end

    it 'accepts true or false' do
      installed['sqlite3'] = [spec('sqlite3', '2.10.2')]
      [true, false].each { |flag| expect(served(flag).check(dependencies).needed).to be_empty }
    end

    it 'rejects anything else' do
      installed['sqlite3'] = [spec('sqlite3', '2.10.2')]
      ['true', 1, nil, {}].each do |flag|
        expect { served(flag).check(dependencies) }.to raise_error(described_class::InvalidPolicyError, /self_build_equivalent must be true or false/)
      end
    end
  end

  context 'when validating a served minimum' do
    let(:artifact) { { 'url' => 'https://example.invalid/sqlite3-2.10.2.gem', 'archive' => 'gem', 'filename' => 'sqlite3-2.10.2.gem', 'sha256' => "sha256:#{'a' * 64}" } }

    def served(minimum)
      package = unit.fetch('packages').first.dup
      minimum == :absent ? package.delete('minimum') : package['minimum'] = minimum
      document = { 'schema' => 1, 'targets' => [{ 'ruby_abi' => RUBY_VERSION.split('.').first(2).join('.'), 'platform' => Gem::Platform.local.to_s,
                                                  'units' => [unit.merge('artifact' => artifact, 'packages' => [package])] }] }
      reader = Lich::DependencyRecovery.new(http_get: ->(_url) { JSON.generate(document) })
      described_class.new(recovery: reader, find_specs: ->(name) { installed.fetch(name, []) }, loaded_specs: active)
    end

    it 'rejects a minimum that is not a version or is above the version' do
      installed['sqlite3'] = [spec('sqlite3', '2.10.2')]
      ['2.10.3', 'not a version', '', 2].each do |minimum|
        expect { served(minimum).check(dependencies) }.to raise_error(described_class::InvalidPolicyError, /minimum is (?:invalid|above its version)/)
      end
    end

    it 'rejects a blank, padded or rewritten minimum that would otherwise pass as a version' do
      installed['sqlite3'] = [spec('sqlite3', '2.10.2')]
      [' ', ' 2.10.1', '2.10.1 ', "2.10.1\n", '2.10.1-1'].each do |minimum|
        expect(Gem::Version.correct?(minimum)).to be(true)
        expect { served(minimum).check(dependencies) }.to raise_error(described_class::InvalidPolicyError, /minimum is invalid/)
      end
    end

    it 'does not start on a version below the strict floor through a blank minimum' do
      installed['sqlite3'] = [spec('sqlite3', '1.3.0')]
      expect { served(' ').check(dependencies) }.to raise_error(described_class::InvalidPolicyError, /minimum is invalid/)
    end

    it 'rejects a canonical prerelease minimum, which startup could never run on' do
      installed['sqlite3'] = [spec('sqlite3', '2.10.2.rc1')]
      expect { served('2.10.2.rc1').check(dependencies) }.to raise_error(described_class::InvalidPolicyError, /minimum is invalid/)
    end

    it 'applies the strict floor when the minimum is absent and the relaxed one when it is present' do
      installed['sqlite3'] = [spec('sqlite3', '2.10.1')]
      expect(served(:absent).check(dependencies).needed).to eq(['sqlite3'])
      expect(served('2.10.2').check(dependencies).needed).to eq(['sqlite3'])
      check = served('2.10.1').check(dependencies)
      expect(check.needed).to be_empty
      expect(check.recommended).to eq(['sqlite3'])
    end
  end

  describe 'RubyInstaller floors on an older Ruby patch' do
    let(:inventory) { target['contract']['ruby_inventory'] }

    def policy_on(ruby_version)
      described_class.new(recovery: recovery, find_specs: ->(name) { installed.fetch(name, []) }, loaded_specs: active, ruby_version: ruby_version)
    end

    before do
      plan.units = []
      inventory['ruby_version'] = '4.0.9'
      inventory['gems']['openssl'] = { 'version' => '4.0.2' }
      installed['openssl'] = [spec('openssl', '4.0.0')]
    end

    it 'starts on a gem below its floor that satisfies the Gemfile and reports it' do
      check = policy_on('4.0.5').check([Gem::Dependency.new('openssl')])
      expect(check.needed).to eq([])
      expect(check.specs.map(&:full_name)).to eq(['openssl-4.0.0'])
      expect(check.relaxed_floors.map { |entry| entry.values_at(:name, :floor) }).to eq([['openssl', Gem::Version.new('4.0.2')]])
    end

    it "still stops on the inventory's Ruby or newer, and the error names the Ruby the policy judged" do
      %w[4.0.9 4.0.10].each do |ruby|
        expect { policy_on(ruby).check([Gem::Dependency.new('openssl')]) }.to raise_error(described_class::RubyInventoryFloorError) { |error|
          expect(error.running_ruby).to eq(ruby)
          expect(error.remedy).to start_with('Reinstall')
        }
      end
    end

    context 'when GemCheck builds the policy without ruby_version:' do
      # GemCheck.verify_windows! relies on this default, so it must be the
      # running Ruby.
      let(:startup_policy) { described_class.new(recovery: recovery, find_specs: ->(name) { installed.fetch(name, []) }, loaded_specs: active) }

      it 'relaxes the floor when the running Ruby is an older patch' do
        stub_const('RUBY_VERSION', '4.0.5')
        expect(startup_policy.check([Gem::Dependency.new('openssl')]).relaxed_floors.map { |entry| entry[:name] }).to eq(['openssl'])
      end

      it "stops with the floor error when the running Ruby is the inventory's" do
        stub_const('RUBY_VERSION', '4.0.9')
        expect { startup_policy.check([Gem::Dependency.new('openssl')]) }.to raise_error(described_class::RubyInventoryFloorError) { |error|
          expect(error.running_ruby).to eq('4.0.9')
        }
      end
    end

    it 'still stops when no installed version satisfies the Gemfile' do
      expect { policy_on('4.0.5').check([Gem::Dependency.new('openssl', '>= 4.0.1')]) }.to raise_error(described_class::RubyInventoryFloorError, /Gemfile requires >= 4.0.1/)
    end

    it 'still stops when the active version does not satisfy the Gemfile' do
      installed['openssl'] << spec('openssl', '4.0.1')
      active['openssl'] = installed['openssl'].first
      expect { policy_on('4.0.5').check([Gem::Dependency.new('openssl', '>= 4.0.1')]) }.to raise_error(described_class::RubyInventoryFloorError)
    end

    it 'reports no relaxed floors when every gem meets its floor' do
      installed['openssl'] = [spec('openssl', '4.0.2')]
      expect(policy_on('4.0.5').check([Gem::Dependency.new('openssl')]).relaxed_floors).to eq([])
    end
  end

  describe 'minimum_ruby_version' do
    def policy_on(ruby_version)
      described_class.new(recovery: recovery, find_specs: ->(name) { installed.fetch(name, []) }, loaded_specs: active, ruby_version: ruby_version)
    end

    before { installed['sqlite3'] = [spec('sqlite3', '2.10.2')] }

    it 'stops a Ruby older than the minimum with the Ruby to install' do
      target['minimum_ruby_version'] = '4.0.9'
      expect { policy_on('4.0.5').check(dependencies) }.to raise_error(described_class::RubyTooOldError, /Ruby 4.0.5 is older.*minimum Ruby 4.0.9/) { |error|
        expect([error.minimum, error.running]).to eq(%w[4.0.9 4.0.5])
        expect(error).to be_a(described_class::LocalInstallationError)
      }
    end

    it 'starts on the minimum Ruby or newer' do
      target['minimum_ruby_version'] = '4.0.9'
      expect(policy_on('4.0.9').check(dependencies).needed).to eq([])
      target['minimum_ruby_version'] = '4.0'
      expect(policy_on('4.0.0').check(dependencies).needed).to eq([])
    end

    it 'treats a malformed value as an invalid policy' do
      ['4.0.9.rc1', ' 4.0.9', '4.0.9-1', '', nil].each do |value|
        target['minimum_ruby_version'] = value
        expect { policy_on('4.0.9').check(dependencies) }.to raise_error(described_class::InvalidPolicyError)
      end
    end
  end
end
