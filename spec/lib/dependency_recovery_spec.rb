# spec/lib/dependency_recovery_spec.rb
require 'digest'
require 'fileutils'
require 'json'
require 'open3'
require 'pp'
require 'socket'
require 'rubygems/package'
require 'stringio'
require 'tmpdir'

require_relative '../../lib/dependency_recovery'
require_relative '../../lib/archive'
require_relative '../support/no_process_expectations'
require_relative '../support/zip_builder'

RSpec.describe Lich::DependencyRecovery do
  include NoProcessExpectations

  let(:gem_home) { Dir.mktmpdir('lich-recovery-gems') }
  let(:manifest_url) { 'https://example.test/R4L5-gem-manifest.json' }
  let(:artifact_url) { 'https://example.test/sqlite3.gem' }
  let(:artifact_body) { 'verified gem payload' }
  let(:installed) { [] }
  let(:recovery_temp_dir) { Dir.mktmpdir('lich-recovery-temp') }
  let(:platform) { Gem::Platform.local.to_s }
  let(:ruby_abi) { RUBY_VERSION.split('.').first(2).join('.') }

  after do
    FileUtils.remove_entry(gem_home) if Dir.exist?(gem_home)
    FileUtils.remove_entry(recovery_temp_dir) if Dir.exist?(recovery_temp_dir)
  end

  before do
    allow(Gem::Specification).to receive(:find_all_by_name).and_return([])
    allow(Gem::Specification).to receive(:latest_spec_for).and_return(nil)
    allow(Gem::Specification).to receive(:reset)
    allow(Gem).to receive(:clear_paths)
  end

  def sha256(value)
    "sha256:#{Digest::SHA256.hexdigest(value)}"
  end

  def manifest_for(units, ruby_abi:, platform:)
    JSON.generate(
      'schema'  => 1,
      'targets' => [{ 'ruby_abi' => ruby_abi, 'platform' => platform, 'units' => units }]
    )
  end

  def gem_unit(name:, artifact_url:, body:, members: nil)
    {
      'id'            => name,
      'members'       => members || [name],
      'artifact'      => {
        'url'      => artifact_url,
        'filename' => "#{name}.gem",
        'sha256'   => sha256(body),
        'archive'  => 'gem'
      },
      'packages'      => [{
        'name'     => name,
        'version'  => '1.2.3',
        'filename' => "#{name}.gem",
        'sha256'   => sha256(body)
      }],
      'install_order' => [name]
    }
  end

  def recovery(artifacts:, extract_zip: nil, install_gem: nil, helper_launcher: nil, relaunch: true)
    described_class.new(
      manifest_url: manifest_url,
      gem_home: gem_home,
      temp_dir: recovery_temp_dir,
      http_get: ->(url) { artifacts.fetch(url) },
      install_gem: install_gem || ->(path, home) { installed << [File.basename(path), home, File.binread(path)] },
      extract_zip: extract_zip,
      helper_launcher: helper_launcher,
      relaunch: relaunch
    )
  end

  context 'Lich version ranges' do
    let(:legacy) { gem_unit(name: 'sqlite3', artifact_url: artifact_url, body: artifact_body) }
    let(:modern) do
      gem_unit(name: 'sqlite3', artifact_url: 'https://example.test/new.gem', body: 'new payload').merge(
        'id' => 'sqlite3-current', 'lich_versions' => { 'min_inclusive' => '5.24.0', 'max_exclusive' => '6.0' }
      ).tap { |unit| unit.fetch('packages').first['version'] = '2.10.2' }
    end

    def ranged_recovery(version, units: [legacy, modern])
      described_class.new(manifest_url: manifest_url, gem_home: gem_home, temp_dir: recovery_temp_dir,
                          lich_version: version, http_get: ->(_url) { manifest_for(units, ruby_abi: ruby_abi, platform: platform) })
    end

    it 'keeps the legacy closure below the lower bound and at the exclusive upper bound' do
      %w[5.23.9 6.0].each do |version|
        expect(ranged_recovery(version).recovery_plan(['sqlite3']).units.map { |unit| unit['id'] }).to eq(['sqlite3'])
      end
    end

    it 'selects the modern closure at the inclusive lower bound for recovery and startup policy' do
      recovery = ranged_recovery('5.24.0')
      expect(recovery.recovery_plan(['sqlite3']).units).to eq([modern])
      expect(recovery.policy_plan(['sqlite3']).target.fetch('units')).to eq([modern])
    end

    it 'rejects invalid, ambiguous or unknown-version range policy before downloading packages' do
      expect(ranged_recovery(nil).recovery_plan(['sqlite3'])).not_to be_success
      modern['lich_versions']['max_exclusive'] = '5.0'
      expect(ranged_recovery('5.24').policy_plan(['sqlite3']).error).to include('empty Lich version range')
      modern['lich_versions'].delete('max_exclusive')
      duplicate = Marshal.load(Marshal.dump(modern)).merge('id' => 'overlap')
      duplicate.fetch('packages').first['version'] = '2.10.3'
      expect(ranged_recovery('5.24', units: [legacy, modern, duplicate]).recovery_plan(['sqlite3']).error).to include('ambiguous ranged')
    end

    it 'requires legacy coverage to precede ranges and rejects withdrawal through alternate units' do
      expect(ranged_recovery('5.24', units: [modern, legacy]).recovery_plan(['sqlite3']).error).to include('legacy coverage')
      target = { 'units' => [legacy], 'withdrawn_members' => ['sqlite3'] }
      expect { Lich::RecoveryUnitPolicy.select(target, '5.24') }.to raise_error(Lich::RecoveryUnitPolicy::Error, /withdrawn member/)
    end

    it 'recovers an added transitive package only with the applicable newer closure' do
      modern['members'] << 'added-child'
      child = { 'name' => 'added-child', 'version' => '1.0', 'filename' => 'added-child.gem', 'sha256' => sha256('child bytes') }
      modern['packages'] << child
      modern['install_order'] = ['added-child', 'sqlite3']
      modern['artifact'] = { 'url' => 'https://example.test/new.zip', 'filename' => 'new.zip', 'archive' => 'zip', 'sha256' => sha256('zip bytes') }
      manifest = manifest_for([legacy, modern], ruby_abi: ruby_abi, platform: platform)
      fetches = []
      fetch = lambda do |url|
        fetches << url
        { manifest_url => manifest, 'https://example.test/new.zip' => 'zip bytes' }.fetch(url)
      end
      extractor = lambda do |_zip, destination|
        File.write(File.join(destination, 'sqlite3.gem'), 'new payload')
        File.write(File.join(destination, 'added-child.gem'), 'child bytes')
      end
      engine = described_class.new(manifest_url: manifest_url, gem_home: gem_home, temp_dir: recovery_temp_dir,
                                   lich_version: '5.24', http_get: fetch, extract_zip: extractor,
                                   install_gem: ->(path, _home) { installed << File.basename(path) })
      expect(engine.recover(['sqlite3'])).to be_success
      expect(installed).to eq(['added-child.gem', 'sqlite3.gem'])
      expect(fetches).not_to include(artifact_url)
      expect(ranged_recovery('5.23').recovery_plan(['sqlite3']).units).to eq([legacy])
    end

    it 'never installs an older shared package via an overlapping legacy closure' do
      legacy['members'] << 'parent'
      legacy['packages'] << legacy['packages'].first.merge('name' => 'parent')
      legacy['install_order'] << 'parent'
      result = ranged_recovery('5.24').recovery_plan(['parent', 'sqlite3'])
      expect(result).not_to be_success
      expect(result.error).to include('does not approve recovery')
    end
  end

  it 'installs an exact, hash-verified single-gem unit into the runtime Gem.dir' do
    unit = gem_unit(name: 'sqlite3', artifact_url: artifact_url, body: artifact_body)
    manifest = manifest_for([unit], ruby_abi: ruby_abi, platform: platform)
    subject = recovery(artifacts: { manifest_url => manifest, artifact_url => artifact_body })

    result = subject.recover(['sqlite3'])

    expect(result).to be_success
    expect(result.installed_gems).to eq(['sqlite3'])
    expect(installed).to eq([['sqlite3.gem', gem_home, artifact_body]])
  end

  it 'uses a workspace beneath Lich TEMP_DIR and cleans it after direct recovery' do
    unit = gem_unit(name: 'sqlite3', artifact_url: artifact_url, body: artifact_body)
    manifest = manifest_for([unit], ruby_abi: ruby_abi, platform: platform)
    workspaces = []
    installer = lambda do |path, home|
      workspaces << File.dirname(path)
      installed << [File.basename(path), home, File.binread(path)]
    end
    subject = recovery(artifacts: { manifest_url => manifest, artifact_url => artifact_body }, install_gem: installer)

    expect(subject.recover(['sqlite3'])).to be_success
    expect(workspaces.first).to start_with(recovery_temp_dir)
    expect(Dir.exist?(workspaces.first)).to be(false)
  end

  it 'does not recreate an existing Lich TEMP_DIR' do
    unit = gem_unit(name: 'sqlite3', artifact_url: artifact_url, body: artifact_body)
    manifest = manifest_for([unit], ruby_abi: ruby_abi, platform: platform)
    subject = recovery(artifacts: { manifest_url => manifest, artifact_url => artifact_body })

    allow(FileUtils).to receive(:mkdir_p).and_call_original
    expect(FileUtils).not_to receive(:mkdir_p).with(recovery_temp_dir)
    expect(subject.recover(['sqlite3'])).to be_success
  end

  it 'cleans the workspace after a direct recovery succeeds' do
    unit = gem_unit(name: 'sqlite3', artifact_url: artifact_url, body: artifact_body)
    manifest = manifest_for([unit], ruby_abi: ruby_abi, platform: platform)
    workspaces = []
    installer = lambda do |path, home|
      workspaces << File.dirname(path)
      installed << [File.basename(path), home, File.binread(path)]
    end
    subject = recovery(artifacts: { manifest_url => manifest, artifact_url => artifact_body }, install_gem: installer)

    expect(subject.recover(['sqlite3'])).to be_success
    expect(Dir.exist?(workspaces.first)).to be(false)
  end

  it 'does not turn a successful recovery into a failure when workspace cleanup is denied' do
    unit = gem_unit(name: 'sqlite3', artifact_url: artifact_url, body: artifact_body)
    manifest = manifest_for([unit], ruby_abi: ruby_abi, platform: platform)
    workspaces = []
    installer = lambda do |path, home|
      workspaces << File.dirname(File.dirname(File.dirname(path)))
      installed << [File.basename(path), home, File.binread(path)]
    end
    subject = recovery(artifacts: { manifest_url => manifest, artifact_url => artifact_body }, install_gem: installer)
    allow(FileUtils).to receive(:remove_entry).and_wrap_original do |original, path|
      raise Errno::EACCES, 'permission denied' if workspaces.include?(path)

      original.call(path)
    end

    expect(subject.recover(['sqlite3'])).to be_success
    expect(Dir.exist?(workspaces.first)).to be(true)
  end

  it 'reports the runtime destination when gem installation is denied' do
    subject = described_class.new(gem_home: gem_home, temp_dir: recovery_temp_dir)
    allow(Gem::Installer).to receive(:at).and_raise(Errno::EACCES, 'permission denied')

    expect { subject.send(:install_gem_file, 'sqlite3.gem', gem_home) }
      .to raise_error(described_class::Error, /#{Regexp.escape(gem_home)}/)
  end

  it 'creates a recovery plan before downloading or installing artifacts' do
    unit = gem_unit(name: 'sqlite3', artifact_url: artifact_url, body: artifact_body)
    manifest = manifest_for([unit], ruby_abi: ruby_abi, platform: platform)
    subject = recovery(artifacts: { manifest_url => manifest, artifact_url => artifact_body })

    plan = subject.recovery_plan(['sqlite3'])

    expect(plan).to be_success
    expect(plan.units).to eq([unit])
    expect(installed).to be_empty
  end

  it 'rejects a corrupted artifact before invoking the installer' do
    unit = gem_unit(name: 'sqlite3', artifact_url: artifact_url, body: artifact_body)
    manifest = manifest_for([unit], ruby_abi: ruby_abi, platform: platform)
    subject = recovery(artifacts: { manifest_url => manifest, artifact_url => 'tampered payload' })

    result = subject.recover(['sqlite3'])

    expect(result).not_to be_success
    expect(result.error).to include('SHA-256 does not match')
    expect(installed).to be_empty
  end

  it 'does not lock or install anything when a later unit artifact is unreachable' do
    first_url = 'https://example.test/first.gem'
    second_url = 'https://example.test/second.gem'
    first = gem_unit(name: 'first', artifact_url: first_url, body: 'first payload')
    second = gem_unit(name: 'second', artifact_url: second_url, body: 'second payload')
    manifest = manifest_for([first, second], ruby_abi: ruby_abi, platform: platform)
    subject = described_class.new(
      manifest_url: manifest_url,
      gem_home: gem_home,
      temp_dir: recovery_temp_dir,
      http_get: lambda do |url|
        case url
        when manifest_url then manifest
        when first_url    then 'first payload'
        when second_url   then raise SocketError, 'release endpoint unavailable'
        end
      end,
      install_gem: ->(path, home) { installed << [File.basename(path), home, File.binread(path)] }
    )
    expect(subject).not_to receive(:with_install_lock)

    result = subject.recover(%w[first second])

    expect(result).not_to be_success
    expect(result.error).to include('Could not stage recovery unit second', 'release endpoint unavailable')
    expect(installed).to be_empty
  end

  it 'fails closed when the manifest has no unit for the requested gem' do
    manifest = manifest_for([], ruby_abi: ruby_abi, platform: platform)
    subject = recovery(artifacts: { manifest_url => manifest })

    result = subject.recover(['unapproved-gem'])

    expect(result).not_to be_success
    expect(result.error).to include('does not approve recovery')
    expect(installed).to be_empty
  end

  it 'rejects a manifest aimed at a different Ruby platform' do
    unit = gem_unit(name: 'sqlite3', artifact_url: artifact_url, body: artifact_body)
    other_platform = platform == 'x64-mingw-ucrt' ? 'x86_64-linux' : 'x64-mingw-ucrt'
    manifest = manifest_for([unit], ruby_abi: ruby_abi, platform: other_platform)
    subject = recovery(artifacts: { manifest_url => manifest })

    result = subject.recover(['sqlite3'])

    expect(result).not_to be_success
    expect(result.error).to include('has no target')
  end

  it 'restores every package in the GTK bundle in its declared install order' do
    bundle_url = 'https://example.test/gtk3-runtime.zip'
    bundle_body = 'verified zip payload'
    packages = [
      { 'name' => 'glib2', 'version' => '4.3.6', 'filename' => 'glib2.gem', 'sha256' => sha256('glib') },
      { 'name' => 'gtk3', 'version' => '4.3.6', 'filename' => 'gtk3.gem', 'sha256' => sha256('gtk') }
    ]
    unit = {
      'id'            => 'gtk3-runtime',
      'members'       => %w[glib2 gtk3],
      'artifact'      => {
        'url'      => bundle_url,
        'filename' => 'gtk3-runtime.zip',
        'sha256'   => sha256(bundle_body),
        'archive'  => 'zip'
      },
      'packages'      => packages,
      'install_order' => %w[glib2 gtk3]
    }
    manifest = manifest_for([unit], ruby_abi: ruby_abi, platform: platform)
    extractor = lambda do |_archive, destination|
      File.binwrite(File.join(destination, 'glib2.gem'), 'glib')
      File.binwrite(File.join(destination, 'gtk3.gem'), 'gtk')
    end
    subject = recovery(artifacts: { manifest_url => manifest, bundle_url => bundle_body },
                       extract_zip: extractor)

    result = subject.recover(['gtk3'])

    expect(result).to be_success
    expect(result.installed_gems).to eq(%w[glib2 gtk3])
    expect(installed.map(&:first)).to eq(%w[glib2.gem gtk3.gem])
    expect(installed.map { |entry| entry[1] }.uniq).to eq([gem_home])
  end

  it 'downloads and extracts a shared bundle artifact only once per recovery' do
    bundle_url = 'https://example.test/runtime-bundle.zip'
    bundle_body = 'verified zip payload'
    first = {
      'id'            => 'first',
      'members'       => ['first'],
      'artifact'      => { 'url' => bundle_url, 'filename' => 'runtime-bundle.zip', 'sha256' => sha256(bundle_body), 'archive' => 'zip' },
      'packages'      => [{ 'name' => 'first', 'version' => '1.2.3', 'filename' => 'first.gem', 'sha256' => sha256('first') }],
      'install_order' => ['first']
    }
    second = {
      'id'            => 'second',
      'members'       => ['second'],
      'artifact'      => first.fetch('artifact'),
      'packages'      => [{ 'name' => 'second', 'version' => '1.2.3', 'filename' => 'second.gem', 'sha256' => sha256('second') }],
      'install_order' => ['second']
    }
    downloads = []
    extractions = []
    extractor = lambda do |_archive, destination|
      extractions << destination
      File.binwrite(File.join(destination, 'first.gem'), 'first')
      File.binwrite(File.join(destination, 'second.gem'), 'second')
    end
    subject = described_class.new(
      manifest_url: manifest_url, gem_home: gem_home, temp_dir: recovery_temp_dir,
      http_get: ->(url) { downloads << url; url == manifest_url ? manifest_for([first, second], ruby_abi: ruby_abi, platform: platform) : bundle_body },
      extract_zip: extractor,
      install_gem: ->(path, home) { installed << [File.basename(path), home] }
    )

    result = subject.recover(%w[first second])

    expect(result).to be_success
    expect(downloads.count(bundle_url)).to eq(1)
    expect(extractions).to have_attributes(length: 1)
    expect(installed).to eq([['first.gem', gem_home], ['second.gem', gem_home]])
  end

  it 'hands a complete native runtime unit to the hidden replacement helper' do
    bundle_url = 'https://example.test/gtk3-runtime.zip'
    bundle_body = 'verified zip payload'
    packages = [
      { 'name' => 'glib2', 'version' => '4.3.6', 'filename' => "glib2-4.3.6-#{platform}.gem", 'sha256' => sha256('glib') },
      { 'name' => 'gtk3', 'version' => '4.3.6', 'filename' => "gtk3-4.3.6-#{platform}.gem", 'sha256' => sha256('gtk') }
    ]
    unit = {
      'id'            => 'gtk3-runtime',
      'members'       => %w[glib2 gtk3],
      'artifact'      => { 'url' => bundle_url, 'filename' => 'gtk3-runtime.zip', 'sha256' => sha256(bundle_body), 'archive' => 'zip' },
      'packages'      => packages,
      'install_order' => %w[glib2 gtk3]
    }
    payloads = []
    extractor = lambda do |_archive, destination|
      File.binwrite(File.join(destination, packages[0]['filename']), 'glib')
      File.binwrite(File.join(destination, packages[1]['filename']), 'gtk')
    end
    allow(Gem).to receive(:win_platform?).and_return(true)
    subject = recovery(
      artifacts: { manifest_url => manifest_for([unit], ruby_abi: ruby_abi, platform: platform), bundle_url => bundle_body },
      extract_zip: extractor,
      helper_launcher: ->(payload_path) { payloads << JSON.parse(File.read(payload_path)) }
    )

    result = subject.recover(['gtk3'], force: true)

    expect(result).to be_success
    expect(result.restart_required).to be(true)
    expect(installed).to be_empty
    expect(payloads.first.fetch('packages').map { |package| package.fetch('name') }).to eq(%w[glib2 gtk3])
  end

  it 'records the Lich version in the replacement payload and in a helper failure entry' do
    body = 'native gem payload'
    unit = {
      'id'            => 'ox',
      'members'       => ['ox'],
      'artifact'      => { 'url' => artifact_url, 'filename' => "ox-1.2.3-#{platform}.gem", 'sha256' => sha256(body), 'archive' => 'gem' },
      'packages'      => [{ 'name' => 'ox', 'version' => '1.2.3', 'filename' => "ox-1.2.3-#{platform}.gem", 'sha256' => sha256(body) }],
      'install_order' => ['ox']
    }
    allow(Gem).to receive(:win_platform?).and_return(true)
    payload_paths = []
    subject = described_class.new(
      manifest_url: manifest_url, gem_home: gem_home, temp_dir: recovery_temp_dir, lich_version: '5.99.0',
      http_get: ->(url) { { manifest_url => manifest_for([unit], ruby_abi: ruby_abi, platform: platform), artifact_url => body }.fetch(url) },
      helper_launcher: ->(path) { payload_paths << path }
    )
    expect(subject.recover(['ox'])).to be_success
    expect(JSON.parse(File.read(payload_paths.first)).fetch('lich_version')).to eq('5.99.0')

    allow(Gem).to receive(:win_platform?).and_return(false)
    described_class.log_helper_failure(payload_paths.first, described_class::Error.new('helper broke'))
    entry = File.read(File.join(recovery_temp_dir, 'lich5-missing-gems.log'))
    expect(entry).to include('Lich5 native gem replacement failure', 'helper broke', 'Lich:            5.99.0',
                             "Ruby path:       #{RbConfig.ruby}", "Gem home:        #{gem_home}", "Working dir:     #{Dir.pwd}")
  end

  it 'indents every line of a multi-line helper error, so none reads as a new log entry' do
    Dir.mktmpdir('lich-helper-log') do |dir|
      payload = File.join(dir, 'payload.json')
      File.write(payload, JSON.generate('temp_dir' => dir))
      allow(Gem).to receive(:win_platform?).and_return(false)
      described_class.log_helper_failure(payload, described_class::Error.new("first line\n[not an entry] second line"))
      lines = File.read(File.join(dir, 'lich5-missing-gems.log')).lines
      expect(lines.grep(/^\[/).length).to eq(1)
      expect(lines).to include("  [not an entry] second line\n")
    end
  end

  it 'defers a native single-gem artifact until the current process has exited' do
    body = 'native gem payload'
    unit = {
      'id'            => 'ox',
      'members'       => ['ox'],
      'artifact'      => { 'url' => artifact_url, 'filename' => "ox-1.2.3-#{platform}.gem", 'sha256' => sha256(body), 'archive' => 'gem' },
      'packages'      => [{ 'name' => 'ox', 'version' => '1.2.3', 'filename' => "ox-1.2.3-#{platform}.gem", 'sha256' => sha256(body) }],
      'install_order' => ['ox']
    }
    allow(Gem).to receive(:win_platform?).and_return(true)
    launcher = spy('replacement helper')
    subject = recovery(
      artifacts: { manifest_url => manifest_for([unit], ruby_abi: ruby_abi, platform: platform), artifact_url => body },
      helper_launcher: launcher
    )

    result = subject.recover(['ox'])

    expect(result).to be_success
    expect(result.restart_required).to be(true)
    expect(launcher).to have_received(:call)
    expect(installed).to be_empty
  end

  it 'schedules a native replacement without a relaunch or the arguments when told not to relaunch' do
    body = 'native gem payload'
    unit = {
      'id'            => 'ox',
      'members'       => ['ox'],
      'artifact'      => { 'url' => artifact_url, 'filename' => "ox-1.2.3-#{platform}.gem", 'sha256' => sha256(body), 'archive' => 'gem' },
      'packages'      => [{ 'name' => 'ox', 'version' => '1.2.3', 'filename' => "ox-1.2.3-#{platform}.gem", 'sha256' => sha256(body) }],
      'install_order' => ['ox']
    }
    allow(Gem).to receive(:win_platform?).and_return(true)
    stub_const('ARGV', ['-aa', 'DOUG', 'account-pw-fixture'])
    written = []
    subject = recovery(
      artifacts: { manifest_url => manifest_for([unit], ruby_abi: ruby_abi, platform: platform), artifact_url => body },
      helper_launcher: ->(payload_path) { written << File.read(payload_path) },
      relaunch: false
    )

    result = subject.recover(['ox'])

    expect(result.restart_required).to be(true)
    payload = JSON.parse(written.fetch(0))
    expect(payload).to have_key('restart')
    expect(payload.fetch('restart')).to be_nil
    expect(written.fetch(0)).not_to include('account-pw-fixture')
  end

  it 'schedules a native replacement that relaunches with the original arguments when told to' do
    body = 'native gem payload'
    unit = {
      'id'            => 'ox',
      'members'       => ['ox'],
      'artifact'      => { 'url' => artifact_url, 'filename' => "ox-1.2.3-#{platform}.gem", 'sha256' => sha256(body), 'archive' => 'gem' },
      'packages'      => [{ 'name' => 'ox', 'version' => '1.2.3', 'filename' => "ox-1.2.3-#{platform}.gem", 'sha256' => sha256(body) }],
      'install_order' => ['ox']
    }
    allow(Gem).to receive(:win_platform?).and_return(true)
    # A one-shot flag: the recovery object follows the relaunch it was given
    # and never reads ARGV to decide; GemCheck.relaunch_after_repair? does.
    stub_const('ARGV', ['--login', 'Doug', '-aa'])
    payloads = []
    subject = recovery(
      artifacts: { manifest_url => manifest_for([unit], ruby_abi: ruby_abi, platform: platform), artifact_url => body },
      helper_launcher: ->(payload_path) { payloads << JSON.parse(File.read(payload_path)) }
    )

    subject.recover(['ox'])

    expect(payloads.fetch(0).fetch('restart').fetch('argv')).to eq(['--login', 'Doug', '-aa'])
  end

  it 'schedules a native replacement that relaunches with the argument list it was given, not ARGV with its password (#2408)' do
    body = 'native gem payload'
    unit = {
      'id'            => 'ox',
      'members'       => ['ox'],
      'artifact'      => { 'url' => artifact_url, 'filename' => "ox-1.2.3-#{platform}.gem", 'sha256' => sha256(body), 'archive' => 'gem' },
      'packages'      => [{ 'name' => 'ox', 'version' => '1.2.3', 'filename' => "ox-1.2.3-#{platform}.gem", 'sha256' => sha256(body) }],
      'install_order' => ['ox']
    }
    allow(Gem).to receive(:win_platform?).and_return(true)
    stub_const('ARGV', ['--login', 'Doug', '--password=pw-eq-fixture'])
    written = []
    subject = recovery(
      artifacts: { manifest_url => manifest_for([unit], ruby_abi: ruby_abi, platform: platform), artifact_url => body },
      helper_launcher: ->(payload_path) { written << File.read(payload_path) },
      relaunch: ['--login', 'Doug']
    )

    subject.recover(['ox'])

    expect(JSON.parse(written.fetch(0)).fetch('restart').fetch('argv')).to eq(['--login', 'Doug'])
    expect(written.fetch(0)).not_to include('pw-eq-fixture')
  end

  describe 'native replacement rollback' do
    let(:work_dir) { File.join(recovery_temp_dir, 'replacement work') }
    let(:rollback_dir) { Dir.glob(File.join(gem_home, '.lich-previous-runtime-*')).fetch(0) }
    let(:runtime_specs) do
      %w[f63_first f63_second].map do |name|
        spec = Gem::Specification.new do |entry|
          entry.name = name
          entry.version = '1.2.3'
          entry.platform = Gem::Platform.new('x64-mingw-ucrt')
        end
        spec.loaded_from = File.join(gem_home, 'specifications', "#{spec.full_name}.gemspec")
        spec
      end
    end
    let(:original_files) do
      runtime_specs.flat_map do |spec|
        [File.join(spec.full_gem_path, 'original.rb'), spec.loaded_from,
         File.join(spec.extension_dir, 'original.dll')]
      end
    end
    let(:packages) do
      runtime_specs.map do |spec|
        path = File.join(work_dir, "#{spec.full_name}.gem")
        { 'name' => spec.name, 'version' => spec.version.to_s, 'filename' => File.basename(path),
          'path' => path, 'sha256' => sha256(spec.name) }
      end
    end
    let(:payload) do
      { 'schema' => 1, 'parent_pid' => Process.pid, 'gem_home' => gem_home,
        'temp_dir' => recovery_temp_dir, 'work_dir' => work_dir, 'packages' => packages,
        'restart' => { 'program' => __FILE__, 'argv' => [], 'chdir' => work_dir } }
    end
    let(:installer) do
      lambda do |path, _home|
        spec = runtime_specs.find { |entry| File.basename(path) == "#{entry.full_name}.gem" }
        [File.join(spec.full_gem_path, 'original.rb'), spec.loaded_from,
         File.join(spec.extension_dir, 'original.dll')].each do |file|
          FileUtils.mkdir_p(File.dirname(file))
          File.write(file, 'replacement')
        end
      end
    end
    let(:subject) do
      described_class.new(gem_home: gem_home, temp_dir: recovery_temp_dir, install_gem: installer)
    end

    before do
      FileUtils.mkdir_p(work_dir)
      original_files.each do |file|
        FileUtils.mkdir_p(File.dirname(file))
        File.write(file, 'original')
      end
      packages.each_with_index do |package, index|
        File.write(package.fetch('path'), package.fetch('name'))
        spec = runtime_specs[index]
        allow(Gem::Specification).to receive(:find_all_by_name).with(spec.name).and_return([spec])
        allow(Gem::Specification).to receive(:find_all_by_name).with(spec.name, anything).and_return([spec])
        allow(Gem::Installer).to receive(:at).with(package.fetch('path'), install_dir: gem_home)
                             .and_return(Gem::Installer.for_spec(spec, install_dir: gem_home))
      end
      allow(subject).to receive(:wait_for_parent_exit)
      allow(subject).to receive(:restart_lich)
    end

    it 'rolls back Windows sharing contention with a second DLL holder, then retries and relaunches with native load' do
      skip 'requires the native Windows loader and sharing rules' unless Gem.win_platform?

      require 'digest/sha2'
      native = $LOADED_FEATURES.find { |path| File.basename(path).match?(/\Asha2\.(?:so|dll)\z/i) }
      raise 'Ruby digest native fixture is unavailable' unless native && File.file?(native)
      blocked = runtime_specs.first.extension_dir
      held_library = File.join(blocked, 'original.dll')
      FileUtils.cp(native, held_library)
      originals = original_files.to_h { |path| [path, File.binread(path)] }
      helper = File.expand_path('../support/native_dll_holder.rb', __dir__)
      environment = { 'RUBYOPT' => nil, 'RUBYLIB' => nil, 'BUNDLER_SETUP' => nil, 'RUBYGEMS_GEMDEPS' => nil }
      input, output, errors, holder = Open3.popen3(environment, RbConfig.ruby, helper, held_library, blocked)
      ready = Timeout.timeout(15) { output.gets }
      unless ready == "native-library-held\n"
        diagnostics = Timeout.timeout(5) { errors.read }
        raise "native library holder failed: #{diagnostics}"
      end
      allow(subject).to receive(:backup_path).and_call_original
      allow(installer).to receive(:call).and_wrap_original do |install, path, home|
        install.call(path, home)
        spec = runtime_specs.find { |entry| File.basename(path) == "#{entry.full_name}.gem" }
        FileUtils.cp(native, File.join(spec.extension_dir, 'original.dll'))
      end
      expect { subject.send(:run_windows_replacement!, payload) }.to raise_error(described_class::Error)
      expect(subject).to have_received(:backup_path).with(blocked, kind_of(String), kind_of(Array))
      expect(installer).not_to have_received(:call)
      expect(subject).not_to have_received(:restart_lich)
      expect(originals.keys.to_h { |path| [path, File.binread(path)] }).to eq(originals)
      expect(Dir.glob(File.join(gem_home, '.lich-previous-runtime-*'))).to be_empty

      input.write('x')
      input.close
      released = Timeout.timeout(15) { holder.value }
      expect(released.success?).to be(true), errors.read
      marker = File.join(recovery_temp_dir, 'native-relaunch-complete')
      relaunch = File.join(recovery_temp_dir, 'native-relaunch.rb')
      File.write(relaunch, "require 'fiddle'\nFiddle.dlopen(#{held_library.inspect}).close\nFile.write(#{marker.inspect}, 'native-load-ok')\n")
      payload['restart'] = { 'program' => relaunch, 'argv' => [], 'chdir' => recovery_temp_dir }
      allow(subject).to receive(:restart_lich).and_call_original
      restarted = subject.send(:run_windows_replacement!, payload)
      _pid, status = Timeout.timeout(15) { Process.waitpid2(restarted) }
      restarted = nil
      expect(status.success?).to be(true)
      expect(File.read(marker)).to eq('native-load-ok')
      expect(subject).to have_received(:restart_lich).once
    ensure
      input.close if input && !input.closed?
      if holder&.alive?
        Process.kill('KILL', holder.pid) rescue nil
        holder.join(5)
      end
      [output, errors].compact.each { |io| io.close unless io.closed? }
      if restarted
        Process.kill('KILL', restarted) rescue nil
        Process.waitpid(restarted) rescue nil
      end
    end

    it 'restores completed moves and preserves untouched originals after a partial backup' do
      blocked = runtime_specs.first.loaded_from
      allow(FileUtils).to receive(:mv).and_wrap_original do |move, from, to|
        raise Errno::EACCES, 'later backup denied' if from == blocked

        move.call(from, to)
      end
      expect(installer).not_to receive(:call)
      expect(subject).not_to receive(:restart_lich)

      expect { subject.send(:run_windows_replacement!, payload) }
        .to raise_error(described_class::Error, /later backup denied/)

      expect(original_files.map { |file| File.read(file) }).to eq(['original'] * original_files.size)
      expect(Dir.glob(File.join(gem_home, '.lich-previous-runtime-*'))).to be_empty
    end

    it 'removes a partial installation before its gemspec exists and restores the original suite' do
      allow(installer).to receive(:call).and_wrap_original do |install, path, home|
        if path == packages.last.fetch('path')
          file = File.join(runtime_specs.last.full_gem_path, 'partial.dll')
          FileUtils.mkdir_p(File.dirname(file))
          File.write(file, 'partial replacement')
          raise IOError, 'second install failed before gemspec'
        end
        install.call(path, home)
      end
      expect(subject).not_to receive(:restart_lich)

      expect { subject.send(:run_windows_replacement!, payload) }
        .to raise_error(IOError, /second install failed before gemspec/)

      expect(original_files.map { |file| File.read(file) }).to eq(['original'] * original_files.size)
      expect(File).not_to exist(File.join(runtime_specs.last.full_gem_path, 'partial.dll'))
      expect(Dir.glob(File.join(gem_home, '.lich-previous-runtime-*'))).to be_empty
    end

    it 'preserves leftover content while removing only empty rollback directories' do
      allow(installer).to receive(:call).and_raise(IOError, 'install failed')
      allow(subject).to receive(:restore_backup).and_wrap_original do |restore, moved|
        restore.call(moved)
        File.write(File.join(rollback_dir, 'retained'), 'recovery evidence')
      end

      expect { subject.send(:run_windows_replacement!, payload) }.to raise_error(IOError, /install failed/)

      expect(Dir.children(rollback_dir)).to eq(['retained'])
      expect(File.read(File.join(rollback_dir, 'retained'))).to eq('recovery evidence')
    end

    it 'does not follow or remove symlinks during empty rollback cleanup' do
      backup_root = File.join(gem_home, 'empty-backup')
      link = File.join(backup_root, 'retained-link')
      FileUtils.mkdir_p(link)
      # Model lstat's symlink result without requiring Windows symlink privileges.
      allow(File).to receive(:lstat).and_call_original
      allow(File).to receive(:lstat).with(link).and_return(instance_double(File::Stat, directory?: false))
      allow(Dir).to receive(:children).and_call_original
      allow(Dir).to receive(:rmdir).and_call_original

      subject.send(:remove_empty_backup_directories, backup_root)

      expect(Dir).not_to have_received(:children).with(link)
      expect(Dir).not_to have_received(:rmdir).with(link)
      expect(Dir.children(backup_root)).to eq(['retained-link'])
    ensure
      allow(File).to receive(:lstat).and_call_original
    end

    it 'preserves the original error when empty rollback cleanup is denied' do
      allow(installer).to receive(:call).and_raise(IOError, 'install failed')
      allow(Dir).to receive(:rmdir).and_raise(Errno::EACCES, 'cleanup denied')

      expect { subject.send(:run_windows_replacement!, payload) }.to raise_error(IOError, /install failed/)

      expect(original_files.map { |file| File.read(file) }).to all(eq('original'))
      expect(Dir).to exist(rollback_dir)
    ensure
      allow(Dir).to receive(:rmdir).and_call_original
    end

    it 'retains a recoverable backup when replacement cleanup fails while restoring other originals' do
      blocked = runtime_specs.first.full_gem_path
      allow(installer).to receive(:call).and_wrap_original do |install, path, home|
        install.call(path, home)
        raise IOError, 'installation interrupted' if path == packages.last.fetch('path')
      end
      allow(FileUtils).to receive(:remove_entry).and_wrap_original do |remove, path|
        raise Errno::EACCES, 'replacement locked' if path == blocked

        remove.call(path)
      end
      expect(subject).not_to receive(:restart_lich)

      expect { subject.send(:run_windows_replacement!, payload) }
        .to raise_error(described_class::Error, /installation interrupted.*rollback incomplete.*backups retained/)

      backup = File.join(rollback_dir, 'gems', runtime_specs.first.full_name, 'original.rb')
      expect(File.read(backup)).to eq('original')
      expect(File.read(File.join(blocked, 'original.rb'))).to eq('replacement')
      expect(original_files.drop(1).map { |file| File.read(file) }).to eq(['original'] * (original_files.size - 1))
    end

    it 'continues restoring other originals when a backup restore move is denied' do
      blocked = runtime_specs.last.loaded_from
      allow(installer).to receive(:call).and_raise(IOError, 'install failed')
      allow(FileUtils).to receive(:mv).and_wrap_original do |move, from, to|
        raise Errno::EACCES, 'restore denied' if to == blocked

        move.call(from, to)
      end

      expect { subject.send(:run_windows_replacement!, payload) }
        .to raise_error(described_class::Error, /install failed.*rollback incomplete.*restore denied/)

      backup = File.join(rollback_dir, 'specifications', "#{runtime_specs.last.full_name}.gemspec")
      expect(File.read(backup)).to eq('original')
      expect((original_files - [blocked]).map { |file| File.read(file) }).to all(eq('original'))
      expect(File).not_to exist(blocked)
    end

    it 'replaces an unregistered existing destination after moving it aside' do
      orphan = File.join(runtime_specs.first.full_gem_path, 'unregistered.dll')
      allow(Gem::Specification).to receive(:find_all_by_name).with(runtime_specs.first.name).and_return([])
      File.write(orphan, 'untouched')

      subject.send(:run_windows_replacement!, payload)

      expect(File).not_to exist(orphan)
      expect(original_files.map { |file| File.read(file) }).to all(eq('replacement'))
      expect(subject).to have_received(:restart_lich).once
    end

    it 'restores an unregistered destination if replacement fails without restarting' do
      orphan = File.join(runtime_specs.first.full_gem_path, 'unregistered.dll')
      allow(Gem::Specification).to receive(:find_all_by_name).with(runtime_specs.first.name).and_return([])
      File.write(orphan, 'untouched')
      allow(installer).to receive(:call).and_wrap_original do |install, path, home|
        install.call(path, home)
        raise IOError, 'replacement failed'
      end
      expect(subject).not_to receive(:restart_lich)

      expect { subject.send(:run_windows_replacement!, payload) }
        .to raise_error(IOError, /replacement failed/)

      expect(File.read(orphan)).to eq('untouched')
      expect(original_files.map { |file| File.read(file) }).to all(eq('original'))
    end

    it 'keeps backup moves under the gem home independently of Lich temp storage' do
      moves = []
      allow(FileUtils).to receive(:mv).and_wrap_original do |move, from, to|
        moves << [from, to]
        move.call(from, to)
      end

      subject.send(:run_windows_replacement!, payload)

      expect(moves).not_to be_empty
      expect(moves.map(&:last)).to all(start_with(File.join(gem_home, '.lich-previous-runtime-')))
      expect(moves.flatten).not_to include(start_with(recovery_temp_dir))
    end

    it 'refuses an occupied backup destination without moving or nesting the source' do
      backup_root = File.join(gem_home, 'occupied-backup')
      source = runtime_specs.first.full_gem_path
      destination = File.join(backup_root, 'gems', runtime_specs.first.full_name)
      FileUtils.mkdir_p(destination)
      File.write(File.join(destination, 'retained'), 'earlier backup')
      moved = []

      expect { subject.send(:backup_path, source, backup_root, moved) }
        .to raise_error(described_class::Error, /backup destination already exists/)

      expect(moved).to be_empty
      expect(File.read(File.join(source, 'original.rb'))).to eq('original')
      expect(Dir.children(destination)).to eq(['retained'])
    end

    it 'replaces the runtime without relaunching when the payload has no restart' do
      payload['restart'] = nil

      subject.send(:run_windows_replacement!, payload)

      expect(original_files.map { |file| File.read(file) }).to all(eq('replacement'))
      expect(subject).not_to have_received(:restart_lich)
      expect(File).not_to exist(work_dir)
    end

    {
      'arguments that are not an array'  => [{ 'argv' => 'lich.rbw -aa DOUG' }, /restart arguments must be an array/],
      'a program that does not exist'    => [{ 'program' => '/nonexistent/lich.rbw' }, /program is invalid/],
      'a working directory that is gone' => [{ 'chdir' => '/nonexistent/lich' }, /working directory is invalid/]
    }.each do |problem, (override, message)|
      it "rejects a restart object with #{problem} before installing anything" do
        payload['restart'] = payload.fetch('restart').merge(override)
        expect(installer).not_to receive(:call)

        expect { subject.send(:run_windows_replacement!, payload) }.to raise_error(described_class::Error, message)
      end
    end

    it 'still rejects a restart entry that is present but malformed' do
      payload['restart'] = 'lich.rbw -aa DOUG'
      expect(installer).not_to receive(:call)

      expect { subject.send(:run_windows_replacement!, payload) }
        .to raise_error(described_class::Error, /restart data must be an object/)
    end

    it 'keeps the verified replacement when old-backup cleanup is denied' do
      allow(FileUtils).to receive(:remove_entry).and_wrap_original do |remove, path|
        raise Errno::EACCES, 'backup cleanup denied' if [rollback_dir, work_dir].include?(path)

        remove.call(path)
      end

      subject.send(:run_windows_replacement!, payload)

      expect(original_files.map { |file| File.read(file) }).to all(eq('replacement'))
      expect(subject).to have_received(:restart_lich).with(payload.fetch('restart'))
      expect(Dir).to exist(rollback_dir)
    end
  end

  describe 'native replacement rollback with real RubyGems' do
    let(:gem_home) { File.realpath(Dir.mktmpdir('lich-recovery-real-gems')) }
    let(:gem_name) { 'lich_f63_fixture' }
    let(:work_dir) { File.join(recovery_temp_dir, 'real replacement') }
    let(:replacement_body) { "FIXTURE_VERSION = '2.0.0'\n" }
    let(:package) do
      path = build_recovery_gem('2.0.0', replacement_body)
      { 'name' => gem_name, 'version' => '2.0.0', 'filename' => File.basename(path),
        'path' => path, 'sha256' => sha256(File.binread(path)) }
    end
    let(:payload) do
      { 'schema' => 1, 'parent_pid' => Process.pid, 'gem_home' => gem_home,
        'temp_dir' => recovery_temp_dir, 'work_dir' => work_dir, 'packages' => [package],
        'restart' => { 'program' => __FILE__, 'argv' => [], 'chdir' => work_dir } }
    end
    let(:subject) { described_class.new(gem_home: gem_home, temp_dir: recovery_temp_dir) }

    around do |example|
      original_home = Gem.dir
      original_path = Gem.path
      original_environment = ENV.to_h.slice('GEM_HOME', 'GEM_PATH')
      # Ambient reset hooks must not repopulate the isolated fixture registry.
      original_reset_hooks = Gem.post_reset_hooks.dup
      Gem.post_reset_hooks.clear
      ENV['GEM_HOME'] = gem_home
      ENV['GEM_PATH'] = gem_home
      Gem.use_paths(gem_home, [gem_home])
      example.run
    ensure
      %w[GEM_HOME GEM_PATH].each { |name| ENV[name] = original_environment[name] }
      Gem.post_reset_hooks.replace(original_reset_hooks)
      Gem.use_paths(original_home, original_path)
    end

    before do
      allow(Gem::Specification).to receive(:find_all_by_name).and_call_original
      allow(Gem::Specification).to receive(:reset).and_call_original
      allow(Gem).to receive(:clear_paths).and_call_original
      FileUtils.mkdir_p(work_dir)
      seed = build_recovery_gem('1.0.0', "FIXTURE_VERSION = '1.0.0'\n")
      subject.send(:install_gem_file, seed, gem_home)
      Gem::Specification.reset
      allow(subject).to receive(:wait_for_parent_exit)
      allow(subject).to receive(:restart_lich)
    end

    # @param dependencies [Hash{String=>String}] runtime dependencies
    # @param plugin [Boolean] ship a lib/rubygems_plugin.rb, so installing
    #   writes a plugins/<name>_plugin.rb stub as the GTK family's gems do
    def build_recovery_gem(version, body, name: gem_name, dependencies: {}, plugin: false)
      source = File.join(recovery_temp_dir, "source-#{name}-#{version}")
      FileUtils.mkdir_p(File.join(source, 'lib'))
      File.write(File.join(source, 'lib', "#{name}.rb"), body)
      File.write(File.join(source, 'lib', 'rubygems_plugin.rb'), "# #{name} #{version} plugin\n") if plugin
      spec = Gem::Specification.new do |entry|
        entry.name = name
        entry.version = version
        entry.summary = 'Isolated dependency recovery regression fixture'
        entry.authors = ['Lich contributors']
        entry.files = ["lib/#{name}.rb"] + (plugin ? ['lib/rubygems_plugin.rb'] : [])
        entry.license = 'MIT'
        entry.homepage = 'https://example.test/'
        dependencies.each { |dependency, requirement| entry.add_runtime_dependency(dependency, requirement) }
      end
      filename = Dir.chdir(source) do
        Gem::DefaultUserInteraction.use_ui(Gem::SilentUI.new) { Gem::Package.build(spec) }
      end
      destination = File.join(work_dir, filename)
      FileUtils.mv(File.join(source, filename), destination)
      destination
    end

    def installed_versions
      Gem::Specification.reset
      Gem::Specification.find_all_by_name(gem_name).map { |spec| spec.version.to_s }
    end

    def expect_original_runtime
      expect(installed_versions).to eq(['1.0.0'])
      file = File.join(gem_home, 'gems', "#{gem_name}-1.0.0", 'lib', "#{gem_name}.rb")
      expect(File.read(file)).to eq("FIXTURE_VERSION = '1.0.0'\n")
      expect(subject).not_to have_received(:restart_lich)
    end

    def fail_after_real_install
      allow(Gem::Installer).to receive(:at).and_wrap_original do |at, *args, **options|
        installer = at.call(*args, **options)
        if options[:force]
          allow(installer).to receive(:install).and_wrap_original do |install|
            install.call
            raise IOError, 'after real install'
          end
        end
        installer
      end
    end

    context 'with a copy in another gem directory, such as the per-user one' do
      let(:user_dir) { File.realpath(Dir.mktmpdir('lich-recovery-user-gems')) }
      let(:outside_copy) { File.join(user_dir, 'gems', "#{gem_name}-2.0.0") }
      let(:outside_body) { "FIXTURE_VERSION = 'user'\n" }

      before do
        # `gem install --user-install` of the accepted version, outside the
        # runtime's gem home.
        subject.send(:install_gem_file, build_recovery_gem('2.0.0', outside_body), user_dir)
        ENV['GEM_PATH'] = [gem_home, user_dir].join(File::PATH_SEPARATOR)
        Gem.use_paths(gem_home, [gem_home, user_dir])
        Gem::Specification.reset
        expect(Gem::Specification.find_all_by_name(gem_name).map(&:base_dir)).to include(user_dir)
      end

      after { FileUtils.remove_entry(user_dir) if Dir.exist?(user_dir) }

      def expect_accepted_replacement_beside_outside_copy
        runtime = File.join(gem_home, 'gems', "#{gem_name}-2.0.0", 'lib', "#{gem_name}.rb")
        expect(File.read(runtime)).to eq(replacement_body)
        expect(File.read(File.join(outside_copy, 'lib', "#{gem_name}.rb"))).to eq(outside_body)
        expect(Dir.exist?(File.join(gem_home, 'gems', "#{gem_name}-1.0.0"))).to be(false)
        expect(subject).to have_received(:restart_lich)
        expect(File.exist?(File.join(recovery_temp_dir, 'lich5-missing-gems.log'))).to be(false)
      end

      it 'installs the accepted copy into the gem home and leaves the outside copy in place' do
        expect { subject.send(:run_windows_replacement!, payload.merge('preserve_newer' => true)) }.not_to raise_error

        expect_accepted_replacement_beside_outside_copy
      end

      it 'does not count the outside copy as the replacement' do
        recovery = described_class.new(gem_home: gem_home, temp_dir: recovery_temp_dir, install_gem: ->(_path, _home) {})
        allow(recovery).to receive(:wait_for_parent_exit)
        allow(recovery).to receive(:restart_lich)
        expect { recovery.send(:run_windows_replacement!, payload.merge('preserve_newer' => true)) }
          .to raise_error(described_class::Error, /#{gem_name} was not installed during native runtime replacement/)
        expect(File.read(File.join(gem_home, 'gems', "#{gem_name}-1.0.0", 'lib', "#{gem_name}.rb"))).to eq("FIXTURE_VERSION = '1.0.0'\n")
        expect(Dir.exist?(outside_copy)).to be(true)
        expect(recovery).not_to have_received(:restart_lich)
      end

      # A load-failure repair runs without preserve_newer. The outside copy
      # may be the one that failed to load, and startup could select it
      # again, so the repair must stop rather than relaunch into it.
      it 'refuses a load-failure repair that would leave the outside copy in place' do
        expect { subject.send(:run_windows_replacement!, payload) }
          .to raise_error(described_class::Error, "installed gem path is outside Ruby runtime: #{outside_copy}")
        expect_original_runtime_beside(outside_copy)
      end

      # With a player-set GEM_HOME, the Ruby installation's own gems are the
      # outside ones. Lich does not install a second runtime there.
      it "refuses a copy in the Ruby installation's gem directory when the gem home is another directory" do
        allow(Gem).to receive(:default_dir).and_return(user_dir)
        expect { subject.send(:run_windows_replacement!, payload.merge('preserve_newer' => true)) }
          .to raise_error(described_class::Error, "installed gem path is outside Ruby runtime: #{outside_copy}")
        expect_original_runtime_beside(outside_copy)
      end

      it "refuses a newer copy in the Ruby installation's gem directory when the gem home is another directory" do
        # Only the newer copy, so the equal-version one cannot stop it first.
        FileUtils.rm_rf(Dir[File.join(user_dir, '*')])
        newer_copy = File.join(user_dir, 'gems', "#{gem_name}-3.0.0")
        subject.send(:install_gem_file, build_recovery_gem('3.0.0', outside_body), user_dir)
        Gem::Specification.reset
        allow(Gem).to receive(:default_dir).and_return(user_dir)
        expect { subject.send(:run_windows_replacement!, payload.merge('preserve_newer' => true)) }
          .to raise_error(described_class::Error, "installed gem path is outside Ruby runtime: #{newer_copy}")
        expect_original_runtime_beside(newer_copy)
      end

      def expect_original_runtime_beside(copy)
        file = File.join(gem_home, 'gems', "#{gem_name}-1.0.0", 'lib', "#{gem_name}.rb")
        expect(File.read(file)).to eq("FIXTURE_VERSION = '1.0.0'\n")
        expect(Dir.exist?(File.join(gem_home, 'gems', "#{gem_name}-2.0.0"))).to be(false)
        expect(File.read(File.join(copy, 'lib', "#{gem_name}.rb"))).to eq(outside_body)
        expect(subject).not_to have_received(:restart_lich)
      end

      context 'when that gem directory is nested inside the gem home' do
        let(:user_dir) { File.join(gem_home, 'other-gem-repository').tap { |dir| FileUtils.mkdir_p(dir) } }

        it 'leaves its copy in place' do
          expect { subject.send(:run_windows_replacement!, payload.merge('preserve_newer' => true)) }.not_to raise_error

          expect_accepted_replacement_beside_outside_copy
        end
      end
    end

    it 'uses real installer paths and recovers after failure before gemspec publication' do
      paths = subject.send(:replacement_package_paths, package)
      allow(Gem::Installer).to receive(:at).and_wrap_original do |at, *args, **options|
        installer = at.call(*args, **options)
        if options[:force]
          allow(installer).to receive(:write_spec).and_raise(IOError, 'before gemspec')
        end
        installer
      end

      expect { subject.send(:run_windows_replacement!, payload) }.to raise_error(IOError, /before gemspec/)

      expect(paths).to all(satisfy { |path| !File.exist?(path) })
      expect_original_runtime

      expect(Dir.glob(File.join(gem_home, '.lich-previous-runtime-*'))).to be_empty
      allow(Gem::Installer).to receive(:at).and_call_original
      subject.send(:run_windows_replacement!, payload)

      expect(installed_versions).to eq(['2.0.0'])
      spec = Gem::Specification.find_by_name(gem_name, '= 2.0.0')
      expect(paths).to contain_exactly(spec.full_gem_path, spec.loaded_from, spec.extension_dir)
      expect(File.read(File.join(spec.full_gem_path, 'lib', "#{gem_name}.rb"))).to eq(replacement_body)
      expect(subject).to have_received(:restart_lich).once
    end

    it 'unregisters a real late-failing install and restores the original without restarting' do
      fail_after_real_install

      expect { subject.send(:run_windows_replacement!, payload) }.to raise_error(IOError, /after real install/)

      expect_original_runtime
      expect(File).not_to exist(File.join(gem_home, 'gems', "#{gem_name}-2.0.0"))
      expect(File).to exist(File.join(gem_home, 'cache', "#{gem_name}-2.0.0.gem"))
      expect(Dir.glob(File.join(gem_home, '.lich-previous-runtime-*'))).to be_empty
    end

    it 'restores an orphan byte for byte after a real install fails' do
      orphan = File.join(gem_home, 'gems', "#{gem_name}-2.0.0", 'orphan.dll')
      FileUtils.mkdir_p(File.dirname(orphan))
      File.binwrite(orphan, "prior\x00content")
      fail_after_real_install

      expect { subject.send(:run_windows_replacement!, payload) }.to raise_error(IOError, /after real install/)

      expect(File.binread(orphan)).to eq("prior\x00content")
      expect(Dir.children(File.dirname(orphan))).to eq(['orphan.dll'])
      expect_original_runtime
    end

    it 'recovers on a separately initiated launch after a helper is killed before writing its gemspec' do
      same_version = build_recovery_gem('1.0.0', "FIXTURE_VERSION = 'reinstalled'\n")
      payload['packages'] = [{ 'name' => gem_name, 'version' => '1.0.0', 'filename' => File.basename(same_version),
                               'path' => same_version, 'sha256' => sha256(File.binread(same_version)) }]
      transaction = File.join(work_dir, 'transaction.json')
      File.write(transaction, JSON.generate(payload))
      helper = <<~RUBY
        require ARGV.shift
        Gem.use_paths(ARGV.shift)
        payload = JSON.parse(File.read(ARGV.shift))
        installer = lambda do |path, home|
          gem = Gem::Installer.at(path, install_dir: home, ignore_dependencies: true, wrappers: false, force: true)
          gem.define_singleton_method(:write_spec) do
            File.write(File.join(payload.fetch('work_dir'), 'installer-interruption'), 'before gemspec')
            Process.kill('KILL', Process.pid)
          end
          gem.install
        end
        recovery = Lich::DependencyRecovery.new(gem_home: Gem.dir, temp_dir: payload.fetch('temp_dir'), install_gem: installer)
        def recovery.wait_for_parent_exit(_pid); end
        def recovery.restart_lich(_restart); raise 'unexpected restart'; end
        recovery.send(:run_windows_replacement!, payload)
      RUBY
      environment = {
        'GEM_HOME' => gem_home, 'GEM_PATH' => gem_home, 'RUBYOPT' => nil, 'RUBYLIB' => nil,
        'BUNDLER_SETUP' => nil, 'RUBYGEMS_GEMDEPS' => nil
      }
      _, stderr, status = Open3.capture3(
        environment, RbConfig.ruby, '-e', helper,
        File.expand_path('../../lib/dependency_recovery.rb', __dir__), gem_home, transaction
      )

      # Windows can report exit 0 for KILL. Require evidence that write_spec
      # was reached, and report the child diagnostics if any state is wrong.
      diagnostics = "Helper status: #{status.inspect}\n#{stderr}"
      expect(File).to exist(File.join(work_dir, 'installer-interruption')), diagnostics
      expect(status.termsig).to eq(Signal.list.fetch('KILL')), diagnostics unless Gem.win_platform?
      expect(installed_versions).to be_empty, diagnostics
      expect(Dir).to exist(File.join(gem_home, 'gems', "#{gem_name}-1.0.0")), diagnostics
      expect(File).not_to exist(File.join(gem_home, 'specifications', "#{gem_name}-1.0.0.gemspec")), diagnostics

      subject.send(:run_windows_replacement!, payload)

      expect(installed_versions).to eq(['1.0.0'])
      expect(File.read(File.join(gem_home, 'gems', "#{gem_name}-1.0.0", 'lib', "#{gem_name}.rb")))
        .to eq("FIXTURE_VERSION = 'reinstalled'\n")
      expect(subject).to have_received(:restart_lich).once
    end

    context 'when repairing a direct sqlite3 unit' do
      let(:gem_name) { 'sqlite3' }

      it 'checks the exact accepted sqlite3 in a fresh process before relaunching' do
        subject.send(:run_windows_replacement!, payload)
        expect(installed_versions).to eq(['2.0.0'])
        expect(subject).to have_received(:restart_lich).once
      end

      context 'when the replacement cannot load' do
        let(:replacement_body) { "raise LoadError, 'fixture sqlite DLL unavailable'\n" }

        it 'restores the prior registration and stops instead of repeatedly restarting' do
          expect { subject.send(:run_windows_replacement!, payload) }
            .to raise_error(described_class::Error, /sqlite3 runtime could not load.*fixture sqlite DLL unavailable/m)
          expect_original_runtime
        end
      end
    end

    context 'when the bundle contains GTK' do
      let(:gem_name) { 'gtk3' }

      # RubyInstaller installed for all users makes its own gem directory
      # read-only, and its operating_system.rb then sets GEM_HOME to the
      # per-user one. The replacement lands there, but a dependency the Ruby
      # installation ships (rake, for the Ruby-GNOME gems) stays in the
      # default gem directory, so the load check must search both.
      context 'when the gem home is not the Ruby installation gem directory' do
        let(:default_dir) { File.realpath(Dir.mktmpdir('lich-recovery-default-gems')) }
        let(:package) do
          path = build_recovery_gem('2.0.0', replacement_body, dependencies: { 'lich_bundled_fixture' => '>= 0' })
          { 'name' => gem_name, 'version' => '2.0.0', 'filename' => File.basename(path),
            'path' => path, 'sha256' => sha256(File.binread(path)) }
        end

        before do
          bundled = build_recovery_gem('1.0.0', "BUNDLED = true\n", name: 'lich_bundled_fixture')
          subject.send(:install_gem_file, bundled, default_dir)
          allow(Gem).to receive(:default_dir).and_return(default_dir)
        end

        after { FileUtils.remove_entry(default_dir) if Dir.exist?(default_dir) }

        it 'finds the replacement dependencies the Ruby installation ships and restarts' do
          subject.send(:run_windows_replacement!, payload)

          expect(installed_versions).to eq(['2.0.0'])
          expect(subject).to have_received(:restart_lich).once
        end
      end

      # A failed replacement must not leave a plugin stub that points at the
      # removed gem, or every later RubyGems command reports a load error.
      context 'when the replacement writes a RubyGems plugin stub' do
        let(:replacement_body) { "raise LoadError, 'fixture native DLL unavailable'\n" }
        let(:stub) { File.join(Gem.plugindir(gem_home), "#{gem_name}_plugin.rb") }
        let(:package) do
          path = build_recovery_gem('2.0.0', replacement_body, plugin: true)
          { 'name' => gem_name, 'version' => '2.0.0', 'filename' => File.basename(path),
            'path' => path, 'sha256' => sha256(File.binread(path)) }
        end

        it 'removes a stub the failed replacement created' do
          expect(File).not_to exist(stub)
          expect { subject.send(:run_windows_replacement!, payload) }.to raise_error(described_class::Error, /GTK runtime could not load/)

          expect_original_runtime
          expect(File).not_to exist(stub)
        end

        it 'restores the stub the prior version had' do
          FileUtils.mkdir_p(File.dirname(stub))
          File.write(stub, "# prior gtk3 plugin stub\n")
          expect { subject.send(:run_windows_replacement!, payload) }.to raise_error(described_class::Error, /GTK runtime could not load/)

          expect_original_runtime
          expect(File.read(stub)).to eq("# prior gtk3 plugin stub\n")
        end

        context 'when the replacement has no plugin but the installed version had a stub' do
          let(:package) do
            path = build_recovery_gem('2.0.0', replacement_body)
            { 'name' => gem_name, 'version' => '2.0.0', 'filename' => File.basename(path),
              'path' => path, 'sha256' => sha256(File.binread(path)) }
          end

          # RubyGems deletes the existing stub when installing a version
          # without a plugin; a failed replacement must bring it back.
          it 'restores the stub RubyGems removed' do
            FileUtils.mkdir_p(File.dirname(stub))
            File.write(stub, "# prior gtk3 plugin stub\n")
            expect { subject.send(:run_windows_replacement!, payload) }.to raise_error(described_class::Error, /GTK runtime could not load/)

            expect_original_runtime
            expect(File.read(stub)).to eq("# prior gtk3 plugin stub\n")
          end
        end

        context 'when the replacement loads' do
          let(:replacement_body) { "FIXTURE_VERSION = '2.0.0'\n" }

          it 'keeps the new stub' do
            subject.send(:run_windows_replacement!, payload)

            expect(installed_versions).to eq(['2.0.0'])
            expect(File.read(stub)).to include("gems/#{gem_name}-2.0.0/lib/rubygems_plugin.rb")
          end
        end
      end

      it 'checks the replacement in a fresh process before restarting Lich' do
        subject.send(:run_windows_replacement!, payload)

        expect(installed_versions).to eq(['2.0.0'])
        expect(subject).to have_received(:restart_lich).once
        expect(Dir.glob(File.join(gem_home, '.lich-previous-runtime-*'))).to be_empty
      end

      context 'with inherited dependency activation settings' do
        let(:replacement_body) do
          "raise 'inherited gem dependency file' if ENV['RUBYGEMS_GEMDEPS']\n"
        end

        around do |example|
          original_environment = ENV.to_h.slice('BUNDLER_SETUP', 'RUBYGEMS_GEMDEPS')
          startup = File.join(recovery_temp_dir, 'unrelated-startup.rb')
          File.write(startup, "raise 'inherited startup file was loaded'\n")
          ENV['BUNDLER_SETUP'] = startup
          ENV['RUBYGEMS_GEMDEPS'] = File.join(recovery_temp_dir, 'unrelated.Gemfile')
          example.run
        ensure
          %w[BUNDLER_SETUP RUBYGEMS_GEMDEPS].each { |name| ENV[name] = original_environment[name] }
        end

        it 'loads only the replacement runtime without inherited startup hooks' do
          subject.send(:run_windows_replacement!, payload)

          expect(installed_versions).to eq(['2.0.0'])
          expect(subject).to have_received(:restart_lich).once
        end
      end

      context 'when GTK cannot load' do
        let(:replacement_body) { "raise LoadError, 'fixture native DLL unavailable'\n" }

        it 'restores the prior bundle and aborts without restarting' do
          expect { subject.send(:run_windows_replacement!, payload) }
            .to raise_error(described_class::Error, /GTK runtime could not load.*fixture native DLL unavailable/m)

          expect_original_runtime
          expect(File).not_to exist(File.join(gem_home, 'gems', 'gtk3-2.0.0'))
        end
      end

      context 'when GTK load hangs' do
        let(:replacement_body) { "sleep 120\n" }

        it 'reaps the probe and restores the prior bundle without restarting' do
          stub_const('Lich::DependencyRecovery::NATIVE_LOAD_TIMEOUT_SECONDS', 0.1)
          probe_pid = nil
          allow(Process).to receive(:spawn).and_wrap_original do |spawn, *args, **options|
            probe_pid = spawn.call(*args, **options)
          end

          expect { subject.send(:run_windows_replacement!, payload) }
            .to raise_error(described_class::Error, /timed out checking/)

          expect_original_runtime
          expect { Process.waitpid(probe_pid, Process::WNOHANG) }.to raise_error(Errno::ECHILD)
        end
      end
    end
  end

  # One Ruby4Lich5 manifest per Windows platform. Only aarch64 is remapped:
  # every other runtime keeps the x64 URL, so a runtime without its own
  # manifest still reads a real one and takes the unsupported-runtime
  # fallback rather than a 404.
  describe '.default_manifest_url' do
    let(:arm) { 'https://github.com/elanthia-online/Ruby4Lich5/releases/download/R4L5-gem-bundle-aarch64-mingw-ucrt/R4L5-gem-manifest.json' }

    it 'reads the ARM64 manifest on native Windows ARM64 Ruby' do
      expect(described_class.default_manifest_url(Gem::Platform.new('aarch64-mingw-ucrt'))).to eq(arm)
      expect(described_class.default_manifest_url('aarch64-mingw-ucrt')).to eq(arm)
    end

    it 'keeps the x64 manifest for x64 and every runtime without its own manifest' do
      %w[x64-mingw-ucrt x86-mingw-ucrt x64-mingw32 x86_64-linux aarch64-linux arm64-darwin].each do |platform|
        expect(described_class.default_manifest_url(Gem::Platform.new(platform))).to eq(described_class::DEFAULT_MANIFEST_URL), platform
      end
    end

    it 'reads its own manifest for every platform RuntimeGemContract publishes' do
      Lich::RuntimeGemContract::PLATFORMS.each do |platform|
        expect(described_class.default_manifest_url(platform)).to include("/R4L5-gem-bundle-#{platform}/R4L5-gem-manifest.json"), platform
      end
    end

    it 'defaults to the running platform' do
      allow(Gem::Platform).to receive(:local).and_return(Gem::Platform.new('aarch64-mingw-ucrt'))
      expect(described_class.default_manifest_url).to eq(arm)
    end
  end

  describe 'manifest URL selection' do
    around do |example|
      saved = ENV.fetch('LICH_GEM_MANIFEST_URL', nil)
      ENV.delete('LICH_GEM_MANIFEST_URL')
      example.run
    ensure
      saved ? ENV['LICH_GEM_MANIFEST_URL'] = saved : ENV.delete('LICH_GEM_MANIFEST_URL')
    end

    def selected_url
      described_class.new.instance_variable_get(:@manifest_url)
    end

    it "uses the running platform's manifest by default" do
      allow(Gem::Platform).to receive(:local).and_return(Gem::Platform.new('aarch64-mingw-ucrt'))
      expect(selected_url).to include('/R4L5-gem-bundle-aarch64-mingw-ucrt/')
      allow(Gem::Platform).to receive(:local).and_return(Gem::Platform.new('x64-mingw-ucrt'))
      expect(selected_url).to eq(described_class::DEFAULT_MANIFEST_URL)
    end

    it 'lets LICH_GEM_MANIFEST_URL override the platform default on any platform' do
      ENV['LICH_GEM_MANIFEST_URL'] = 'https://example.test/override/R4L5-gem-manifest.json'
      %w[aarch64-mingw-ucrt x64-mingw-ucrt].each do |platform|
        allow(Gem::Platform).to receive(:local).and_return(Gem::Platform.new(platform))
        expect(selected_url).to eq('https://example.test/override/R4L5-gem-manifest.json'), platform
      end
    end
  end

  describe '#library_path' do
    let(:lib) { File.expand_path('../../lib', __dir__) }

    def error_raised_in(file)
      locations = eval('caller_locations(0)', binding, file, 1)
      StandardError.new('boom').tap { |error| error.set_backtrace(locations) }
    end

    # Only reader files are named: the first frame in lib/ can be the
    # require_relative in dependency_recovery.rb itself.
    it 'does not name dependency_recovery.rb for an error with no reader frame' do
      error = error_raised_in(File.join(lib, 'dependency_recovery.rb'))

      expect(described_class.allocate.send(:library_path, error, 'lib/archive.rb')).to eq('lib/archive.rb')
    end

    it 'names the reader file in the first reader frame' do
      error = error_raised_in(File.join(lib, 'archive/tar_gz.rb'))

      expect(described_class.allocate.send(:library_path, error, 'lib/archive.rb')).to eq('lib/archive/tar_gz.rb')
    end
  end

  describe '#parse_https_uri!' do
    let(:subject) { described_class.new(manifest_url: manifest_url, gem_home: gem_home) }

    it 'returns an HTTPS URI object rather than opening a string through URI.open' do
      uri = subject.send(:parse_https_uri!, 'https://example.test/gem.gem', 'artifact URL')

      expect(uri).to be_a(URI::HTTPS)
      expect(uri).to respond_to(:open)
    end

    it 'rejects non-HTTPS and command-like values' do
      %w[http://example.test/gem.gem |not-a-command].each do |value|
        expect { subject.send(:parse_https_uri!, value, 'artifact URL') }
          .to raise_error(described_class::Error)
      end
    end
  end

  describe 'bounded HTTPS transfers' do
    let(:subject) { described_class.new(gem_home: gem_home, temp_dir: recovery_temp_dir) }
    let(:uri) { double('HTTPS URI') }
    let(:options) do
      {
        'User-Agent' => 'Lich5 dependency recovery',
        open_timeout: described_class::HTTP_OPEN_TIMEOUT_SECONDS,
        read_timeout: described_class::HTTP_READ_TIMEOUT_SECONDS
      }
    end

    it 'uses explicit connection and read timeouts when downloading an artifact' do
      remote = StringIO.new('artifact')
      allow(remote).to receive(:base_uri).and_return(nil)
      allow(subject).to receive(:parse_https_uri!).and_return(uri)
      expect(uri).to receive(:open).with(options).and_yield(remote)
      destination = File.join(recovery_temp_dir, 'artifact.gem')

      subject.send(:download_to, 'https://example.test/artifact.gem', destination)

      expect(File.binread(destination)).to eq('artifact')
    end

    # Only the manifest asks for identity: #fetch decodes a compressed body
    # itself, while artifacts keep Net::HTTP's decoding and their digest check.
    it 'uses the same timeouts, and asks for an uncompressed body, when fetching the manifest' do
      remote = StringIO.new('{"schema":1}')
      allow(remote).to receive(:base_uri).and_return(nil)
      allow(subject).to receive(:parse_https_uri!).and_return(uri)
      expect(uri).to receive(:open).with(options.merge('Accept-Encoding' => 'identity')).and_yield(remote)

      expect(subject.send(:fetch, 'https://example.test/manifest.json')).to eq('{"schema":1}')
    end
  end

  describe 'ZIP extraction' do
    let(:zip_path) { File.join(recovery_temp_dir, 'bundle.zip') }
    let(:destination) { File.join(recovery_temp_dir, 'packages') }
    let(:subject) { described_class.new(manifest_url: manifest_url, gem_home: gem_home, temp_dir: recovery_temp_dir) }

    it 'extracts in-process on Windows, without PowerShell, WScript, or any other program' do
      allow(Gem).to receive(:win_platform?).and_return(true)
      File.binwrite(zip_path, ZipBuilder.build([{ name: 'gtk3.gem', data: 'gtk', descriptor: true }]))
      expect_no_process(subject, Lich::Archive, Lich::Archive::Zip)

      subject.send(:extract_zip_file, zip_path, destination)

      expect(File.binread(File.join(destination, 'gtk3.gem'))).to eq('gtk')
      expect(Dir.children(recovery_temp_dir).sort).to eq(%w[bundle.zip packages])
    end

    it 'names the archive and the reason when extraction fails' do
      File.binwrite(zip_path, ZipBuilder.build([{ name: '../escape.gem', data: 'x' }]))

      expect { subject.send(:extract_zip_file, zip_path, destination) }
        .to raise_error(described_class::Error, %r{Could not extract bundle\.zip into .*packages: unsafe archive entry: \.\./escape\.gem})
    end

    it 'names the archive when the destination cannot be created' do
      File.binwrite(zip_path, ZipBuilder.build([{ name: 'gtk3.gem', data: 'gtk' }]))
      File.write(destination, 'a file where the directory should go')

      expect { subject.send(:extract_zip_file, zip_path, destination) }
        .to raise_error(described_class::Error, /Could not extract bundle\.zip into .*packages: File exists/)
    end

    it 'names the archive when two entries would collide on disk' do
      File.binwrite(zip_path, ZipBuilder.build([{ name: 'clash', data: 'x' }, { name: 'clash/', data: '', method: :store }]))

      expect { subject.send(:extract_zip_file, zip_path, destination) }
        .to raise_error(described_class::Error, /Could not extract bundle\.zip into .*packages: archive entry is both a file and a directory: clash/)
    end

    it 'stages a real ZIP bundle for the native replacement helper' do
      allow(Gem).to receive(:win_platform?).and_return(true)
      bundle_url = 'https://example.test/R4L5-gem-bundle.zip'
      packages = [
        { 'name' => 'glib2', 'version' => '4.3.9', 'filename' => "glib2-4.3.9-#{platform}.gem", 'sha256' => sha256('glib') },
        { 'name' => 'gtk3', 'version' => '4.3.9', 'filename' => "gtk3-4.3.9-#{platform}.gem", 'sha256' => sha256('gtk') }
      ]
      bundle_body = ZipBuilder.build([
                                       { name: packages[0]['filename'], data: 'glib', descriptor: true },
                                       { name: packages[1]['filename'], data: 'gtk', descriptor: true },
                                       { name: 'resolution-lock.json', data: '{}' }
                                     ])
      unit = {
        'id'            => 'gtk3-runtime',
        'members'       => %w[glib2 gtk3],
        'artifact'      => { 'url' => bundle_url, 'filename' => 'R4L5-gem-bundle.zip', 'sha256' => sha256(bundle_body), 'archive' => 'zip' },
        'packages'      => packages,
        'install_order' => %w[glib2 gtk3]
      }
      staged = []
      engine = described_class.new(
        manifest_url: manifest_url, gem_home: gem_home, temp_dir: recovery_temp_dir,
        http_get: { manifest_url => manifest_for([unit], ruby_abi: ruby_abi, platform: platform), bundle_url => bundle_body }.method(:fetch),
        helper_launcher: lambda do |payload_path|
          JSON.parse(File.read(payload_path)).fetch('packages').each do |package|
            staged << [package.fetch('name'), File.binread(package.fetch('path'))]
          end
        end
      )

      result = engine.recover(['gtk3'], force: true)

      expect(result).to be_success
      expect(result.restart_required).to be(true)
      expect(staged).to eq([%w[glib2 glib], %w[gtk3 gtk]])
    end

    # LoadError is not a StandardError: unless extract_zip_file turns it into
    # a recovery Error, it escapes #recover's boot guard and GemCheck.
    it 'returns a failed result naming the reader when the ZIP reader cannot be loaded' do
      bundle_url = 'https://example.test/R4L5-gem-bundle.zip'
      package = { 'name' => 'gtk3', 'version' => '4.3.9', 'filename' => 'gtk3.gem', 'sha256' => sha256('gtk') }
      bundle_body = ZipBuilder.build([{ name: 'gtk3.gem', data: 'gtk' }])
      unit = {
        'id'            => 'gtk3-runtime',
        'members'       => %w[gtk3],
        'artifact'      => { 'url' => bundle_url, 'filename' => 'R4L5-gem-bundle.zip', 'sha256' => sha256(bundle_body), 'archive' => 'zip' },
        'packages'      => [package],
        'install_order' => %w[gtk3]
      }
      engine = described_class.new(
        manifest_url: manifest_url, gem_home: gem_home, temp_dir: recovery_temp_dir,
        http_get: { manifest_url => manifest_for([unit], ruby_abi: ruby_abi, platform: platform), bundle_url => bundle_body }.method(:fetch),
        install_gem: ->(path, home) { installed << [File.basename(path), home] }
      )
      missing = File.expand_path('../../lib/archive', __dir__)
      allow(engine).to receive(:require_relative).with('archive')
                                                 .and_raise(LoadError.new("cannot load such file -- #{missing}").tap { |e| e.define_singleton_method(:path) { missing } })

      result = nil
      expect { result = engine.recover(['gtk3'], force: true) }.not_to raise_error
      expect(result).not_to be_success
      expect(result.error).to include('Recovery cannot extract archives: lib/archive.rb is missing')
      expect(installed).to be_empty
    end
  end

  describe '#require_filename!' do
    let(:subject) { described_class.new(manifest_url: manifest_url, gem_home: gem_home) }

    it 'rejects dot-only filenames' do
      %w[. .. ...].each do |filename|
        expect { subject.send(:require_filename!, filename, 'artifact') }
          .to raise_error(described_class::Error, /filename is unsafe/)
      end
    end

    it 'accepts ordinary filenames' do
      expect { subject.send(:require_filename!, 'sqlite3.gem', 'artifact') }.not_to raise_error
    end
  end
  describe 'accepted policy and upgrade transactions' do
    let(:unit) { gem_unit(name: 'sqlite3', artifact_url: artifact_url, body: artifact_body) }
    let(:manifest) { manifest_for([unit], ruby_abi: ruby_abi, platform: platform) }
    let(:subject) { recovery(artifacts: { manifest_url => manifest, artifact_url => artifact_body }) }

    it 'validates all applicable units even when an invalid one is not requested' do
      invalid = gem_unit(name: 'other', artifact_url: artifact_url, body: artifact_body)
      invalid['packages'].first['sha256'] = 'invalid'
      data = manifest_for([unit, invalid], ruby_abi: ruby_abi, platform: platform)
      subject = recovery(artifacts: { manifest_url => data })
      expect(subject.policy_plan(['sqlite3']).error).to include('SHA-256')
      expect(installed).to be_empty
    end

    it 'rejects duplicate applicable targets rather than picking the first' do
      data = JSON.parse(manifest)
      data['targets'] << data['targets'].first.dup
      subject = recovery(artifacts: { manifest_url => JSON.generate(data) })
      expect(subject.policy_plan(['sqlite3']).error).to include('duplicate targets')
    end

    it 'classifies a well-formed manifest without this platform as an unsupported runtime' do
      other_platform = platform == 'aarch64-mingw-ucrt' ? 'x64-mingw-ucrt' : 'aarch64-mingw-ucrt'
      subject = recovery(artifacts: { manifest_url => manifest_for([unit], ruby_abi: ruby_abi, platform: other_platform) })
      plan = subject.policy_plan(['sqlite3'])
      expect(plan.error_kind).to eq(:unsupported_runtime)
      expect(plan.error).to include('has no target')
      expect(installed).to be_empty
    end

    it 'classifies a well-formed manifest without this Ruby ABI as an unsupported runtime' do
      subject = recovery(artifacts: { manifest_url => manifest_for([unit], ruby_abi: '99.0', platform: platform) })
      expect(subject.policy_plan(['sqlite3']).error_kind).to eq(:unsupported_runtime)
    end

    {
      'an empty targets list'       => ->(targets) { targets.clear },
      'a bare string target'        => ->(targets) { targets << 'x64-mingw-ucrt' },
      'a numeric ruby_abi'          => ->(targets) { targets << targets.first.merge('ruby_abi' => 4.0, 'platform' => 'other-platform') },
      'a target without a platform' => ->(targets) { targets << targets.first.except('platform') }
    }.each do |shape, mutate|
      it "keeps #{shape} an invalid policy, not an unsupported runtime" do
        data = JSON.parse(manifest)
        mutate.call(data['targets'])
        plan = recovery(artifacts: { manifest_url => JSON.generate(data) }).policy_plan(['sqlite3'])
        expect(plan.error_kind).to eq(:invalid)
        expect(plan.error).not_to include('has no target')
        expect(installed).to be_empty
      end
    end

    it 'keeps duplicate applicable targets an invalid policy, not an unsupported runtime' do
      data = JSON.parse(manifest)
      data['targets'] << data['targets'].first.dup
      subject = recovery(artifacts: { manifest_url => JSON.generate(data) })
      expect(subject.policy_plan(['sqlite3']).error_kind).to eq(:invalid)
    end

    it 'rejects empty policy rather than reporting all dependencies satisfied' do
      subject = recovery(artifacts: { manifest_url => manifest_for([], ruby_abi: ruby_abi, platform: platform) })
      expect(subject.policy_plan(['sqlite3']).error).to include('no recovery units')
    end

    it 'reports an unavailable policy without making runtime changes' do
      subject = described_class.new(gem_home: gem_home, temp_dir: recovery_temp_dir, http_get: ->(_) { raise SocketError, 'offline' }, sleeper: ->(_) {})
      expect(subject.policy_plan(['sqlite3']).error).to include('offline')
      expect(installed).to be_empty
    end

    [Net::ProtocolError, Net::HTTPBadResponse].each do |error_class|
      it "classifies #{error_class} as a policy acquisition failure" do
        subject = described_class.new(gem_home: gem_home, temp_dir: recovery_temp_dir, http_get: ->(_) { raise error_class, 'proxy failure' }, sleeper: ->(_) {})
        plan = subject.policy_plan(['sqlite3'])
        expect(plan.error_kind).to eq(:acquisition)
        expect(plan.error).to include('proxy failure')
        expect(installed).to be_empty
      end
    end

    it 'bounds the whole manifest fetch and parse operation' do
      expect(Timeout).to receive(:timeout).with(described_class::MANIFEST_TIMEOUT_SECONDS).and_raise(Timeout::Error)
      expect(subject.policy_plan(['sqlite3'])).not_to be_success
      expect(installed).to be_empty
    end

    it 'rejects oversized manifest bytes' do
      subject = recovery(artifacts: { manifest_url => 'x' * (described_class::MAX_MANIFEST_BYTES + 1) })
      expect(subject.policy_plan(['sqlite3']).error).to include('size limit')
    end

    it 'bounds the whole staging operation before starting a helper' do
      plan = subject.recovery_plan(['sqlite3'])
      expect(Timeout).to receive(:timeout).with(described_class::DOWNLOAD_TIMEOUT_SECONDS, described_class::StagingTimeoutError).and_raise(described_class::StagingTimeoutError)
      result = subject.recover(['sqlite3'], plan: plan, restart: true)
      expect(result).not_to be_success
      expect(result.error_kind).to eq(:timeout)
      expect(installed).to be_empty
      expect(Dir.children(recovery_temp_dir)).to be_empty
    end

    it 'retains timeout classification through unit staging and removes partial downloads before any runtime write' do
      plan = subject.recovery_plan(['sqlite3'])
      expect(subject).not_to receive(:with_install_lock)
      allow(subject).to receive(:download_to) do |_url, path|
        File.binwrite(path, 'partial download')
        raise Net::ReadTimeout, 'slow connection'
      end
      result = subject.recover(['sqlite3'], plan: plan, restart: true)
      expect(result.error_kind).to eq(:timeout)
      expect(result.error).to include('timed out')
      expect(installed).to be_empty
      expect(Dir.children(gem_home)).to be_empty
      expect(Dir.children(recovery_temp_dir)).to be_empty
    end

    it 'cleans staging when the actual whole-transaction deadline interrupts a download' do
      plan = subject.recovery_plan(['sqlite3'])
      stub_const('Lich::DependencyRecovery::DOWNLOAD_TIMEOUT_SECONDS', 0.03)
      expect(subject).not_to receive(:with_install_lock)
      allow(subject).to receive(:download_to) do |_url, path|
        File.binwrite(path, 'partial download')
        sleep 1
      end
      result = subject.recover(['sqlite3'], plan: plan, restart: true)
      expect(result.error_kind).to eq(:timeout)
      expect(installed).to be_empty
      expect(Dir.children(gem_home)).to be_empty
      expect(Dir.children(recovery_temp_dir)).to be_empty
    end

    it 'starts only one helper for multiple complete units, including pure repairs' do
      second = gem_unit(name: 'other', artifact_url: 'https://example.test/other.gem', body: 'other')
      data = manifest_for([unit, second], ruby_abi: ruby_abi, platform: platform)
      payloads = []
      subject = recovery(artifacts: { manifest_url => data, artifact_url => artifact_body, 'https://example.test/other.gem' => 'other' },
                         helper_launcher: ->(path) { payloads << JSON.parse(File.read(path)) })
      result = subject.recover(%w[sqlite3 other], force: true, restart: true, preserve_newer: true)
      expect(result).to be_success
      expect(result.restart_required).to be(true)
      expect(installed).to be_empty
      expect(payloads.length).to eq(1)
      expect(payloads.first.fetch('packages').map { |package| package.fetch('name') }).to eq(%w[sqlite3 other])
      expect(payloads.first.fetch('preserve_newer')).to be(true)
    end

    it 'does not launch a repair helper when the gem home is unwritable' do
      allow(File).to receive(:open).and_call_original
      expect(File).to receive(:open).with(File.join(gem_home, described_class::LOCK_FILENAME), anything, anything).and_raise(Errno::EACCES)
      expect(subject).not_to receive(:schedule_runtime_replacement)
      result = subject.recover(['sqlite3'], restart: true)
      shown = Gem.win_platform? ? gem_home.tr('/', '\\') : gem_home
      expect(result.error_kind).to eq(:gem_home_not_writable)
      expect(result.error).to eq("Writing to #{shown} was denied (EACCES), so gems cannot be installed. Give your account permission to modify it.")
      expect(installed).to be_empty
    end

    it 'preserves a newer installed package when backing up versions for a floor repair' do
      newer = Gem::Specification.new { |spec| spec.name = 'sqlite3'; spec.version = '9.0' }
      newer.loaded_from = File.join(gem_home, 'specifications', 'sqlite3-9.0.gemspec')
      FileUtils.mkdir_p(File.dirname(newer.loaded_from))
      File.write(newer.loaded_from, 'newer registration')
      allow(Gem::Specification).to receive(:find_all_by_name).with('sqlite3').and_return([newer])
      moved = []
      subject.send(:backup_existing_packages, unit.fetch('packages'), File.join(gem_home, 'backup'), moved, preserve_newer: true)
      expect(moved).to be_empty
      expect(File.read(newer.loaded_from)).to eq('newer registration')
    end
  end

  describe 'policy fetch retry and saved manifest' do
    let(:unit) { gem_unit(name: 'sqlite3', artifact_url: artifact_url, body: artifact_body) }
    let(:manifest) { manifest_for([unit], ruby_abi: ruby_abi, platform: platform) }
    let(:cache_dir) { Dir.mktmpdir('lich-manifest-cache') }
    let(:cache_path) { File.join(cache_dir, 'data', described_class::MANIFEST_CACHE_FILENAME) }
    let(:sleeps) { [] }
    let(:responses) { [] }
    let(:requests) { [] }

    after { FileUtils.remove_entry(cache_dir) if Dir.exist?(cache_dir) }

    def http_error(status)
      OpenURI::HTTPError.new(status, StringIO.new.tap { |io| io.define_singleton_method(:status) { status.split(' ', 2) } })
    end

    def reader(url: manifest_url, cache: cache_path, lich_version: '5.25.0')
      described_class.new(
        manifest_url: url, gem_home: gem_home, temp_dir: recovery_temp_dir, manifest_cache_path: cache, lich_version: lich_version,
        sleeper: ->(seconds) { sleeps << seconds },
        http_get: lambda do |requested|
          requests << requested
          response = responses.empty? ? manifest : responses.shift
          raise response if response.is_a?(Exception)

          response
        end
      )
    end

    # A live plan startup accepted: plan, then save, as GemCheck does after
    # activation.
    def accept(subject = reader)
      plan = subject.policy_plan(['sqlite3'])
      subject.save_accepted_manifest(plan)
      plan
    end

    def prime_cache
      expect(accept).to be_success
      requests.clear
    end

    it 'retries a failed signed release-asset redirect once, then uses the fresh response' do
      responses << http_error('618 jwt:expired')
      plan = reader.policy_plan(['sqlite3'])
      expect(plan).to be_success
      expect(plan).not_to be_cached
      expect(requests.length).to eq(2)
      expect(sleeps).to eq([described_class::MANIFEST_RETRY_DELAY_SECONDS])
    end

    it 'retries a dropped connection once' do
      responses << Errno::ECONNRESET.new
      expect(reader.policy_plan(['sqlite3'])).to be_success
      expect(requests.length).to eq(2)
    end

    it 'does not retry a client error that a retry cannot change' do
      responses << http_error('404 Not Found')
      plan = reader(cache: nil).policy_plan(['sqlite3'])
      expect(plan.error_kind).to eq(:acquisition)
      expect(requests.length).to eq(1)
      expect(sleeps).to be_empty
    end

    it 'retries a body cut short, then uses the full response' do
      responses << described_class::IncompleteTransferError.new('manifest body ended after 10 of 20 bytes')
      plan = reader(cache: nil).policy_plan(['sqlite3'])
      expect(plan).to be_success
      expect(requests.length).to eq(2)
    end

    it 'retries a compressed body that fails to decode' do
      responses << Zlib::DataError.new('invalid stored block lengths')
      expect(reader(cache: nil).policy_plan(['sqlite3'])).to be_success
      expect(requests.length).to eq(2)
    end

    it 'uses the saved copy when every body is cut short' do
      prime_cache
      2.times { responses << described_class::IncompleteTransferError.new('manifest body ended after 10 of 20 bytes') }
      plan = reader.policy_plan(['sqlite3'])
      expect(plan).to be_cached
      expect(plan.acquisition_error).to include('IncompleteTransferError', '10 of 20')
    end

    it 'still treats a complete malformed manifest as invalid, without a retry or the saved copy' do
      prime_cache
      responses << manifest[0, manifest.length / 2]
      plan = reader.policy_plan(['sqlite3'])
      expect(plan.error_kind).to eq(:invalid)
      expect(plan).not_to be_cached
      expect(requests.length).to eq(1)
    end

    it 'gives up after the second failed attempt' do
      2.times { responses << SocketError.new('offline') }
      plan = reader(cache: nil).policy_plan(['sqlite3'])
      expect(plan.error_kind).to eq(:acquisition)
      expect(plan.error).to include('offline')
      expect(requests.length).to eq(2)
    end

    it 'saves nothing when planning alone' do
      expect(reader.policy_plan(['sqlite3'])).to be_success
      expect(File).not_to exist(cache_path)
    end

    it 'saves the manifest of a live plan startup accepted' do
      prime_cache
      saved = JSON.parse(File.read(cache_path))
      expect(saved).to include('schema' => 1, 'url' => manifest_url, 'lich_version' => '5.25.0', 'manifest' => manifest, 'sha256' => sha256(manifest))
      expect(Time.iso8601(saved.fetch('fetched_at'))).to be_within(60).of(Time.now)
    end

    it 'does not save an invalid manifest or replace the saved copy with it' do
      prime_cache
      invalid = JSON.parse(manifest)
      invalid['targets'].first['units'].first['packages'].first['sha256'] = 'invalid'
      responses << JSON.generate(invalid)
      expect(accept.error_kind).to eq(:invalid)
      expect(JSON.parse(File.read(cache_path)).fetch('manifest')).to eq(manifest)
    end

    it 'keeps the saved copy when startup rejects a newly fetched manifest that planned' do
      prime_cache
      rejected = JSON.parse(manifest).merge('note' => 'rejected by startup')
      responses << JSON.generate(rejected)
      expect(reader.policy_plan(['sqlite3'])).to be_success # but never accepted, so never saved

      2.times { responses << SocketError.new('offline') }
      plan = reader.policy_plan(['sqlite3'])
      expect(plan).to be_cached
      expect(JSON.parse(JSON.parse(File.read(cache_path)).fetch('manifest'))).not_to include('note')
    end

    it 'never saves a cached plan' do
      prime_cache
      before = File.read(cache_path)
      2.times { responses << SocketError.new('offline') }
      plan = reader.policy_plan(['sqlite3'])
      expect(plan).to be_cached
      reader.save_accepted_manifest(plan)
      expect(File.read(cache_path)).to eq(before)
    end

    it 'replaces the saved copy with each newly accepted manifest' do
      prime_cache
      newer = JSON.parse(manifest).merge('note' => 'republished')
      responses << JSON.generate(newer)
      expect(accept).to be_success
      expect(JSON.parse(JSON.parse(File.read(cache_path)).fetch('manifest'))).to include('note' => 'republished')
    end

    it 'plans from the saved copy, validated again, when the manifest cannot be fetched' do
      prime_cache
      fetched_at = JSON.parse(File.read(cache_path)).fetch('fetched_at')
      2.times { responses << http_error('618 jwt:expired') }
      plan = reader.policy_plan(['sqlite3'])
      expect(plan).to be_success
      expect(plan).to be_cached
      expect(plan.fetched_at).to eq(fetched_at)
      expect(plan.acquisition_error).to include('618 jwt:expired')
      expect(plan.units.map { |entry| entry.fetch('id') }).to eq(['sqlite3'])
      expect(installed).to be_empty
    end

    it 'never consults the saved copy for an invalid manifest' do
      prime_cache
      responses << '{invalid'
      plan = reader.policy_plan(['sqlite3'])
      expect(plan.error_kind).to eq(:invalid)
      expect(plan).not_to be_cached
    end

    it 'ignores a saved copy for another manifest URL' do
      prime_cache
      other = 'https://mirror.example.test/R4L5-gem-manifest.json'
      2.times { responses << SocketError.new('offline') }
      plan = reader(url: other).policy_plan(['sqlite3'])
      expect(plan.error_kind).to eq(:acquisition)
      expect(plan.error).to include('offline')
    end

    it 'ignores a saved copy from another Lich version, as after an update' do
      prime_cache
      2.times { responses << SocketError.new('offline') }
      plan = reader(lich_version: '5.26.0').policy_plan(['sqlite3'])
      expect(plan.error_kind).to eq(:acquisition)
      expect(plan).not_to be_cached

      2.times { responses << SocketError.new('offline') }
      expect(reader.policy_plan(['sqlite3'])).to be_cached
    end

    it 'saves over the copy from an earlier Lich version on the first fetch after an update' do
      prime_cache
      expect(accept(reader(lich_version: '5.26.0'))).to be_success
      expect(JSON.parse(File.read(cache_path))).to include('lich_version' => '5.26.0')
    end

    it 'ignores an altered or corrupt saved copy' do
      prime_cache
      saved = JSON.parse(File.read(cache_path))
      File.write(cache_path, JSON.generate(saved.merge('manifest' => saved.fetch('manifest').sub('1.2.3', '9.9.9'))))
      2.times { responses << SocketError.new('offline') }
      expect(reader.policy_plan(['sqlite3']).error_kind).to eq(:acquisition)

      File.write(cache_path, '{corrupt')
      2.times { responses << SocketError.new('offline') }
      expect(reader.policy_plan(['sqlite3']).error_kind).to eq(:acquisition)
    end

    it 'does not save a live manifest with no target for this runtime' do
      other_platform = platform == 'aarch64-mingw-ucrt' ? 'x64-mingw-ucrt' : 'aarch64-mingw-ucrt'
      responses << manifest_for([unit], ruby_abi: ruby_abi, platform: other_platform)
      expect(accept.error_kind).to eq(:unsupported_runtime)
      expect(File).not_to exist(cache_path)
    end

    it 'ignores a saved copy for a different runtime during an outage' do
      prime_cache
      expect(File).to exist(cache_path)
      other_platform = platform == 'aarch64-mingw-ucrt' ? 'x64-mingw-ucrt' : 'aarch64-mingw-ucrt'
      allow(Gem::Platform).to receive(:local).and_return(Gem::Platform.new(other_platform))
      2.times { responses << SocketError.new('offline') }

      plan = reader.policy_plan(['sqlite3'])
      expect(plan.error_kind).to eq(:acquisition)
      expect(plan).not_to be_cached
    end

    it 'keeps a valid plan when the copy cannot be saved' do
      FileUtils.mkdir_p(File.dirname(cache_path))
      FileUtils.mkdir_p(cache_path) # a directory where the file belongs
      expect(accept).to be_success
      expect(Dir.glob("#{cache_path}.*.tmp")).to be_empty
    end

    it 'neither saves nor reads a copy without a cache path' do
      expect(accept(reader(cache: nil))).to be_success
      expect(File).not_to exist(cache_path)
    end

    context 'with a real HTTP server that ends a response early' do
      # Plain HTTP on loopback stands in for the release CDN; only the HTTPS
      # URL check is relaxed, so the real fetch, Net::HTTP and OpenURI run.
      let(:server) { TCPServer.new('127.0.0.1', 0) }
      let(:url) { "http://127.0.0.1:#{server.addr[1]}/R4L5-gem-manifest.json" }
      let(:connections) { [] }

      after { server.close unless server.closed? }

      def gzip(text)
        StringIO.new.tap do |io|
          writer = Zlib::GzipWriter.new(io)
          writer.write(text)
          writer.close
        end.string
      end

      # Decodes to well over Net::HTTP's 16 KB inflate chunk, so a cut gzip
      # stream that Net::HTTP decoded itself would yield a non-empty prefix
      # of the JSON. The padding units' digests keep it from compressing
      # away.
      let(:large_manifest) do
        padding = Array.new(200) { |index| gem_unit(name: "padding-#{index}", artifact_url: "#{artifact_url}?#{index}", body: "padding #{index}") }
        manifest_for([unit, *padding], ruby_abi: ruby_abi, platform: platform)
      end

      def gzip_reply(body, keep: 1.0)
        packed = gzip(body)
        "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: #{packed.bytesize}\r\n\r\n#{packed[0, (packed.bytesize * keep).floor]}"
      end

      # Answers each connection with the next raw reply, then closes it.
      def serve(*replies)
        Thread.new do
          replies.each do |reply|
            client = server.accept
            connections << client.readpartial(4096)
            client.write(reply)
            client.close
          end
        end
      end

      def live_reader
        described_class.new(manifest_url: url, gem_home: gem_home, temp_dir: recovery_temp_dir, manifest_cache_path: cache_path,
                            lich_version: '5.25.0', sleeper: ->(_) {}).tap do |subject|
          allow(subject).to receive(:parse_https_uri!) { |value, _label| URI.parse(value.to_s) }
        end
      end

      def save_copy
        saver = reader(url: url)
        allow(saver).to receive(:parse_https_uri!) { |value, _label| URI.parse(value.to_s) }
        expect(accept(saver)).to be_success
      end

      {
        'headers and then a closed connection'   => ->(_) { "HTTP/1.1 200 OK\r\nContent-Length: 40\r\n\r\n" },
        'a body shorter than its Content-Length' => ->(body) { "HTTP/1.1 200 OK\r\nContent-Length: #{body.bytesize}\r\n\r\n#{body[0, 10]}" },
        'a compressed body cut short'            => lambda do |body|
          packed = gzip(body)
          "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: #{packed.bytesize}\r\n\r\n#{packed[0, packed.bytesize / 2]}"
        end
      }.each do |label, reply|
        it "retries #{label}, then plans from the saved copy" do
          save_copy
          thread = serve(instance_exec(manifest, &reply), instance_exec(manifest, &reply))
          plan = live_reader.policy_plan(['sqlite3'])
          thread.join(5)
          expect(connections.length).to eq(2)
          expect(plan).to be_cached
          expect(plan.acquisition_error).to include('IncompleteTransferError')
        end
      end

      it 'asks for the manifest uncompressed' do
        thread = serve("HTTP/1.1 200 OK\r\nContent-Length: #{manifest.bytesize}\r\n\r\n#{manifest}")
        expect(live_reader.policy_plan(['sqlite3'])).to be_success
        thread.join(5)
        expect(connections.first).to match(/^Accept-Encoding: identity\r$/i)
      end

      it 'has a large manifest that decodes past one inflate chunk' do
        expect(large_manifest.bytesize).to be > 4 * 16_384
        expect(gzip(large_manifest).bytesize).to be > 16_384 / 2
      end

      [0.5, 0.75].each do |keep|
        it "retries a large compressed body cut at #{(keep * 100).to_i}%, then plans from the saved copy" do
          save_copy
          thread = serve(gzip_reply(large_manifest, keep: keep), gzip_reply(large_manifest, keep: keep))
          plan = live_reader.policy_plan(['sqlite3'])
          thread.join(5)
          expect(connections.length).to eq(2)
          expect(plan).to be_cached
          expect(plan.acquisition_error).to include('IncompleteTransferError')
        end
      end

      it 'decodes a complete compressed body from a server that compresses anyway' do
        thread = serve(gzip_reply(large_manifest))
        plan = live_reader.policy_plan(['sqlite3'])
        thread.join(5)
        expect(plan).to be_success
        expect(plan).not_to be_cached
        expect(connections.length).to eq(1)
      end

      it 'uses a complete response from the same server' do
        thread = serve("HTTP/1.1 200 OK\r\nContent-Length: #{manifest.bytesize}\r\n\r\n#{manifest}")
        plan = live_reader.policy_plan(['sqlite3'])
        thread.join(5)
        expect(plan).to be_success
        expect(plan).not_to be_cached
        expect(connections.length).to eq(1)
      end
    end

    it 'does not use the saved copy for a repair plan' do
      prime_cache
      2.times { responses << SocketError.new('offline') }
      expect(reader.recovery_plan(['sqlite3'])).not_to be_success
    end
  end

  describe 'manifest body completeness' do
    let(:subject) { described_class.new(manifest_url: 'https://example.test/m.json', gem_home: gem_home, temp_dir: recovery_temp_dir) }

    def response(body, headers)
      StringIO.new(body).tap do |io|
        OpenURI::Meta.init(io)
        headers.each { |name, value| io.meta_add_field(name, value) }
        io.base_uri = URI('https://example.test/m.json')
      end
    end

    def fetch_with(remote)
      allow_any_instance_of(URI::HTTPS).to receive(:open).and_yield(remote)
      subject.send(:fetch, 'https://example.test/m.json')
    end

    it 'raises an incomplete transfer when fewer bytes arrive than Content-Length announces' do
      expect { fetch_with(response('{"schema":', 'content-length' => '40')) }
        .to raise_error(described_class::IncompleteTransferError, /10 of 40 bytes/)
    end

    it 'accepts a body that matches its Content-Length' do
      expect(fetch_with(response('{"schema":1}', 'content-length' => '12'))).to eq('{"schema":1}')
    end

    it 'accepts a body without a Content-Length, or with one that does not describe it' do
      expect(fetch_with(response('{"a":1}', {}))).to eq('{"a":1}')
      expect(fetch_with(response('{"a":1}', 'content-length' => '99', 'content-range' => 'bytes 0-6/99'))).to eq('{"a":1}')
    end

    # The request asks for identity, so a compressed body arrives as sent.
    it 'decodes a gzip or deflate body a server sent anyway' do
      packed = Zlib.gzip('{"a":1}')
      expect(fetch_with(response(packed, 'content-length' => packed.bytesize.to_s, 'content-encoding' => 'gzip'))).to eq('{"a":1}')
      expect(fetch_with(response(packed, 'content-encoding' => 'x-gzip'))).to eq('{"a":1}')
      expect(fetch_with(response(Zlib::Deflate.deflate('{"a":1}'), 'content-encoding' => 'deflate'))).to eq('{"a":1}')
    end

    it 'checks a compressed body against its Content-Length' do
      packed = Zlib.gzip('{"a":1}')
      expect { fetch_with(response(packed[0, 10], 'content-length' => packed.bytesize.to_s, 'content-encoding' => 'gzip')) }
        .to raise_error(described_class::IncompleteTransferError, /10 of #{packed.bytesize} bytes/)
    end

    # Without a Content-Length, only the gzip stream itself shows the cut:
    # its end or its footer is missing. Both are Zlib errors, which the
    # retry treats as acquisition errors.
    it 'raises a Zlib error for a gzip body cut short without a Content-Length' do
      packed = Zlib.gzip(JSON.generate('padding' => Array.new(2_000) { |index| Digest::SHA256.hexdigest(index.to_s) }))
      [packed.bytesize / 2, packed.bytesize - 4].each do |kept|
        expect { fetch_with(response(packed[0, kept], 'content-encoding' => 'gzip')) }.to raise_error(Zlib::Error)
      end
      expect(described_class::ACQUISITION_ERRORS).to include(Zlib::Error)
    end

    it 'treats an encoding it cannot decode as an acquisition error, not invalid policy' do
      expect { fetch_with(response('{"a":1}', 'content-encoding' => 'br')) }
        .to raise_error(described_class::UnsupportedEncodingError, /br is not supported/)
      expect(described_class::UnsupportedEncodingError.ancestors).to include(IOError)
    end

    it 'limits the decoded size of a gzip or deflate body' do
      oversize = ' ' * (described_class::MAX_MANIFEST_BYTES + 1)
      expect { fetch_with(response(Zlib.gzip(oversize), 'content-encoding' => 'gzip')) }.to raise_error(described_class::Error, /size limit/)
      expect { fetch_with(response(Zlib::Deflate.deflate(oversize), 'content-encoding' => 'deflate')) }.to raise_error(described_class::Error, /size limit/)
    end

    # A deflate body is inflated in chunks: one that decodes far past the
    # limit stops near it instead of building the whole string first.
    it 'stops inflating a deflate body once it passes the limit' do
      packed = Zlib::Deflate.deflate(' ' * (20 * described_class::MAX_MANIFEST_BYTES))
      yielded = 0
      allow_any_instance_of(Zlib::Inflate).to receive(:inflate).and_wrap_original do |original, data, &block|
        original.call(data) { |chunk| yielded += chunk.bytesize; block&.call(chunk) }
      end
      expect { fetch_with(response(packed, 'content-encoding' => 'deflate')) }.to raise_error(described_class::Error, /size limit/)
      expect(yielded).to be > described_class::MAX_MANIFEST_BYTES
      expect(yielded).to be < 2 * described_class::MAX_MANIFEST_BYTES
    end

    it 'raises a Zlib error for a deflate body cut short' do
      packed = Zlib::Deflate.deflate(JSON.generate('padding' => Array.new(2_000) { |index| Digest::SHA256.hexdigest(index.to_s) }))
      [packed.bytesize / 2, packed.bytesize - 2].each do |kept|
        expect { fetch_with(response(packed[0, kept], 'content-encoding' => 'deflate')) }.to raise_error(Zlib::Error)
      end
    end

    # Like an uncompressed empty body, these are failed downloads, which the
    # retry and the saved copy handle, not invalid policy.
    it 'raises an incomplete transfer for a compressed body that decodes to nothing' do
      expect { fetch_with(response(Zlib.gzip(''), 'content-encoding' => 'gzip')) }
        .to raise_error(described_class::IncompleteTransferError, /decoded to nothing/)
      expect { fetch_with(response(Zlib::Deflate.deflate(''), 'content-encoding' => 'deflate')) }
        .to raise_error(described_class::IncompleteTransferError, /decoded to nothing/)
    end

    it 'checks an identity-encoded body' do
      expect { fetch_with(response('{"a"', 'content-length' => '7', 'content-encoding' => 'identity')) }
        .to raise_error(described_class::IncompleteTransferError)
    end
  end

  describe '#wait_for_parent_exit' do
    # Mirrors WindowsProcessApi: open returns [handle, nil] or [nil, error],
    # wait returns [result, error], close takes the handle.
    let(:fake_api_class) do
      Class.new do
        attr_reader :calls

        def initialize(open:, wait: nil)
          @open = open
          @wait = wait
          @calls = []
        end

        def open(pid)
          @calls << [:open, pid]
          @open
        end

        def wait(handle, milliseconds)
          @calls << [:wait, handle, milliseconds]
          raise @wait if @wait.is_a?(Exception)

          @wait
        end

        def close(handle)
          @calls << [:close, handle]
        end
      end
    end
    let(:api_constants) { described_class::WindowsProcessApi }

    def waiter(api)
      described_class.new(gem_home: gem_home, temp_dir: recovery_temp_dir, windows_process_api: api)
    end

    context 'on Windows (stubbed kernel32)' do
      before do
        allow(Gem).to receive(:win_platform?).and_return(true)
        expect(Process).not_to receive(:kill)
      end

      it 'returns once the process handle is signalled, and closes it' do
        api = fake_api_class.new(open: [:handle, nil], wait: [api_constants::WAIT_OBJECT_0, 0])
        waiter(api).send(:wait_for_parent_exit, '4242')
        expect(api.calls).to eq([[:open, 4242], [:wait, :handle, 120_000], [:close, :handle]])
      end

      it 'converts a fractional timeout to whole milliseconds without rounding down to zero' do
        api = fake_api_class.new(open: [:handle, nil], wait: [api_constants::WAIT_OBJECT_0, 0])
        waiter(api).send(:wait_for_parent_exit, 1, timeout: 0.0001)
        expect(api.calls[1]).to eq([:wait, :handle, 1])
      end

      it 'treats a process id that names no process as already exited' do
        api = fake_api_class.new(open: [nil, api_constants::ERROR_INVALID_PARAMETER])
        waiter(api).send(:wait_for_parent_exit, 4242)
        expect(api.calls).to eq([[:open, 4242]])
      end

      it 'fails with the Windows error when the process cannot be opened for another reason' do
        api = fake_api_class.new(open: [nil, 5])
        expect { waiter(api).send(:wait_for_parent_exit, 4242) }
          .to raise_error(described_class::Error, /could not open Lich process 4242.*Windows error 5/)
        expect(api.calls).to eq([[:open, 4242]])
      end

      it 'keeps the existing timeout message when Lich is still running, and closes the handle' do
        api = fake_api_class.new(open: [:handle, nil], wait: [api_constants::WAIT_TIMEOUT, 0])
        expect { waiter(api).send(:wait_for_parent_exit, 4242) }
          .to raise_error(described_class::Error, 'timed out waiting for Lich to exit before native gem replacement')
        expect(api.calls.last).to eq([:close, :handle])
      end

      it 'fails with the wait result and Windows error when the wait itself fails, and closes the handle' do
        api = fake_api_class.new(open: [:handle, nil], wait: [0xFFFF_FFFF, 6])
        expect { waiter(api).send(:wait_for_parent_exit, 4242) }
          .to raise_error(described_class::Error, /could not wait for Lich process 4242.*wait result 4294967295, Windows error 6/)
        expect(api.calls.last).to eq([:close, :handle])
      end

      it 'closes the handle when the wait raises' do
        api = fake_api_class.new(open: [:handle, nil], wait: Interrupt.new)
        expect { waiter(api).send(:wait_for_parent_exit, 4242) }.to raise_error(Interrupt)
        expect(api.calls.last).to eq([:close, :handle])
      end

      it 'rejects a parent pid that is not an integer before calling Windows' do
        api = fake_api_class.new(open: [:handle, nil])
        expect { waiter(api).send(:wait_for_parent_exit, 'not-a-pid') }.to raise_error(ArgumentError)
        expect(api.calls).to be_empty
      end
    end

    context 'with native Windows processes' do
      before { skip 'requires native Windows process handles' unless Gem.win_platform? }

      it 'returns for an exited process that Process.kill(0) still reports as running' do
        # Ruby keeps a spawned child's handle open until Process.wait, the
        # same way any other holder (a launcher, a console host) keeps an
        # exited Lich openable. This is the state the old kill(0) loop
        # mistook for a running Lich.
        child = Process.spawn(RbConfig.ruby, '-e', 'exit 7')
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        waiter(described_class::WindowsProcessApi).send(:wait_for_parent_exit, child, timeout: 30)

        expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 30
        expect(Process.kill(0, child)).to eq(1)
        Process.wait(child)
        expect($?.exitstatus).to eq(7)
      end

      it 'times out while the process is still running' do
        child = Process.spawn(RbConfig.ruby, '-e', 'sleep 60')
        begin
          expect { waiter(described_class::WindowsProcessApi).send(:wait_for_parent_exit, child, timeout: 0.5) }
            .to raise_error(described_class::Error, /timed out waiting for Lich to exit/)
        ensure
          Process.kill('KILL', child) rescue nil
          Process.wait(child) rescue nil
        end
      end

      it 'returns at once for a process id that names no process' do
        child = Process.spawn(RbConfig.ruby, '-e', 'exit 0')
        Process.wait(child)
        waiter(described_class::WindowsProcessApi).send(:wait_for_parent_exit, child, timeout: 30)
      end
    end

    context 'off Windows' do
      before { skip 'covers the non-Windows polling path' if Gem.win_platform? }

      it 'returns once the process is gone' do
        child = Process.spawn(RbConfig.ruby, '-e', 'exit 0')
        Process.wait(child)
        waiter(fake_api_class.new(open: [:unused, nil])).send(:wait_for_parent_exit, child, timeout: 5)
      end

      it 'times out while the process is still running' do
        child = Process.spawn(RbConfig.ruby, '-e', 'sleep 60')
        begin
          expect { waiter(fake_api_class.new(open: [:unused, nil])).send(:wait_for_parent_exit, child, timeout: 0.3) }
            .to raise_error(described_class::Error, 'timed out waiting for Lich to exit before native gem replacement')
        ensure
          Process.kill('KILL', child) rescue nil
          Process.wait(child) rescue nil
        end
      end
    end
  end

  describe 'gem home write preflight' do
    let(:launcher) { spy('replacement helper') }

    # Builds a real .gem so the executables check reads a genuine spec.
    def built_gem(executables: [], name: 'sqlite3')
      source = Dir.mktmpdir('preflight-gem-source', recovery_temp_dir)
      FileUtils.mkdir_p(File.join(source, 'lib'))
      File.write(File.join(source, 'lib', "#{name}.rb"), "# fixture\n")
      executables.each do |executable|
        FileUtils.mkdir_p(File.join(source, 'exe'))
        File.write(File.join(source, 'exe', executable), "#!/usr/bin/env ruby\n")
      end
      spec = Gem::Specification.new do |entry|
        entry.name = name
        entry.version = '1.2.3'
        entry.summary = 'Preflight fixture'
        entry.authors = ['Lich contributors']
        entry.files = ["lib/#{name}.rb"] + executables.map { |executable| "exe/#{executable}" }
        entry.bindir = 'exe'
        entry.executables = executables
        entry.license = 'MIT'
        entry.homepage = 'https://example.test/'
      end
      filename = Dir.chdir(source) { Gem::DefaultUserInteraction.use_ui(Gem::SilentUI.new) { Gem::Package.build(spec) } }
      File.binread(File.join(source, filename))
    end

    def preflight_recovery(body)
      unit = gem_unit(name: 'sqlite3', artifact_url: artifact_url, body: body)
      recovery(artifacts: { manifest_url => manifest_for([unit], ruby_abi: ruby_abi, platform: platform), artifact_url => body },
               helper_launcher: launcher)
    end

    def probe_leftovers
      Dir.glob(File.join(gem_home, '**', '.lich-write-probe-*'), File::FNM_DOTMATCH)
    end

    def skip_unless_posix_permissions
      skip 'POSIX permission bits' if Gem.win_platform?
      skip 'root ignores permission bits' if Process.uid.zero?
    end

    def lock_dir(path)
      FileUtils.mkdir_p(path)
      File.chmod(0o555, path)
    end

    after do
      Dir.glob(File.join(gem_home, '**', '*'), File::FNM_DOTMATCH).each do |path|
        File.chmod(0o755, path) if File.directory?(path) && !File.symlink?(path)
      end
    end

    it 'installs when every directory is writable, and leaves no probe files behind' do
      FileUtils.mkdir_p(File.join(gem_home, 'plugins'))
      result = preflight_recovery(built_gem).recover(['sqlite3'])

      expect(result).to be_success
      expect(installed.map(&:first)).to eq(['sqlite3.gem'])
      expect(probe_leftovers).to be_empty
    end

    it 'refuses before installing when the plugins directory is not writable, naming it' do
      skip_unless_posix_permissions
      plugins = File.join(gem_home, 'plugins')
      lock_dir(plugins)

      result = preflight_recovery(built_gem).recover(['sqlite3'])

      expect(result).not_to be_success
      expect(result.error_kind).to eq(:gem_home_not_writable)
      expect(result.error).to eq("#{plugins} is not writable, so gems cannot be installed. Make it writable for your user (chmod u+w \"#{plugins}\").")
      expect(installed).to be_empty
      expect(probe_leftovers).to be_empty
    end

    it 'refuses before scheduling the replacement helper, so Lich does not exit into a failure' do
      skip_unless_posix_permissions
      lock_dir(File.join(gem_home, 'plugins'))

      result = preflight_recovery(built_gem).recover(['sqlite3'], force: true, restart: true)

      expect(result.error_kind).to eq(:gem_home_not_writable)
      expect(result.restart_required).to be_falsey
      expect(launcher).not_to have_received(:call)
    end

    it 'refuses when writing into a gem home directory is denied, naming it' do
      skip_unless_posix_permissions
      gems = File.join(gem_home, 'gems')
      lock_dir(gems)

      result = preflight_recovery(built_gem).recover(['sqlite3'])

      expect(result.error_kind).to eq(:gem_home_not_writable)
      expect(result.error).to eq("Writing to #{gems} was denied (EACCES), so gems cannot be installed. Give your account permission to modify it.")
      expect(installed).to be_empty
    end

    it 'probes a missing directory through the parent RubyGems would create it in' do
      skip_unless_posix_permissions
      # An earlier recovery left its lock file, so the lock opens without
      # creating anything and the preflight is what meets the denial.
      File.write(File.join(gem_home, described_class::LOCK_FILENAME), '')
      File.chmod(0o555, gem_home)
      begin
        result = preflight_recovery(built_gem).recover(['sqlite3'])
        expect(result.error_kind).to eq(:gem_home_not_writable)
        expect(result.error).to start_with("Writing to #{gem_home} was denied")
      ensure
        File.chmod(0o755, gem_home)
      end
    end

    # 5.24.0's first startup repair is usually what creates the lock file,
    # so a gem home that refuses writes most often has none yet.
    it 'reports a gem home that refuses the lock file it has not created yet, before the helper starts' do
      skip_unless_posix_permissions
      File.chmod(0o555, gem_home)
      begin
        result = preflight_recovery(built_gem).recover(['sqlite3'], force: true, restart: true, preserve_newer: true)
        expect(result.error_kind).to eq(:gem_home_not_writable)
        expect(result.error).to eq("Writing to #{gem_home} was denied (EACCES), so gems cannot be installed. Give your account permission to modify it.")
        expect(launcher).not_to have_received(:call)
      ensure
        File.chmod(0o755, gem_home)
      end
      expect(File.exist?(File.join(gem_home, described_class::LOCK_FILENAME))).to be(false)
    end

    it 'names the lock file itself when it exists but cannot be opened for writing' do
      skip_unless_posix_permissions
      lock = File.join(gem_home, described_class::LOCK_FILENAME)
      File.write(lock, '')
      File.chmod(0o444, lock)

      result = preflight_recovery(built_gem).recover(['sqlite3'], force: true, restart: true)

      expect(result.error_kind).to eq(:gem_home_not_writable)
      expect(result.error).to start_with("Writing to #{lock} was denied (EACCES)")
      expect(launcher).not_to have_received(:call)
    end

    it 'names the nearest existing parent when the gem home cannot be created' do
      skip_unless_posix_permissions
      parent = Dir.mktmpdir('preflight-parent', recovery_temp_dir)
      File.chmod(0o555, parent)
      missing_home = File.join(parent, 'gems', '4.0.0')
      subject = described_class.new(gem_home: missing_home, temp_dir: recovery_temp_dir)
      begin
        expect { subject.send(:with_install_lock) { raise 'lock was acquired' } }
          .to raise_error(described_class::GemHomeNotWritableError, /\AWriting to #{Regexp.escape(parent)} was denied/)
      ensure
        File.chmod(0o755, parent)
      end
    end

    it 'keeps the old message for a refusal while the lock is held, such as the helper moving a gem aside' do
      subject = described_class.new(gem_home: gem_home, temp_dir: recovery_temp_dir)

      expect { subject.send(:with_install_lock) { raise Errno::EACCES, 'gems/sqlite3-1.2.3' } }
        .to raise_error(described_class::Error, /\ACannot write Ruby runtime gem directory #{Regexp.escape(gem_home)}/) { |error|
          expect(error).not_to be_a(described_class::GemHomeNotWritableError)
        }
    end

    it 'closes the lock file after the block, including when it raises' do
      subject = described_class.new(gem_home: gem_home, temp_dir: recovery_temp_dir)
      opened = []
      allow(File).to receive(:open).and_wrap_original do |original, *args, **kw|
        original.call(*args, **kw).tap { |file| opened << file }
      end

      subject.send(:with_install_lock) { nil }
      expect { subject.send(:with_install_lock) { raise ArgumentError, 'boom' } }.to raise_error(ArgumentError)

      expect(opened.size).to eq(2)
      expect(opened).to all(be_closed)
    end

    it 'does not refuse a non-plugins directory only because File.writable? is false (RubyGems writes into it anyway)' do
      specifications = File.join(gem_home, 'specifications')
      FileUtils.mkdir_p(specifications)
      allow(File).to receive(:writable?).and_call_original
      allow(File).to receive(:writable?).with(specifications).and_return(false)

      expect(preflight_recovery(built_gem).recover(['sqlite3'])).to be_success
    end

    it 'does not judge a plugins directory that does not exist yet by its parent' do
      allow(File).to receive(:writable?).and_call_original
      allow(File).to receive(:writable?).with(gem_home).and_return(false)

      expect(File.exist?(File.join(gem_home, 'plugins'))).to be(false)
      expect(preflight_recovery(built_gem).recover(['sqlite3'])).to be_success
    end

    it 'checks the bin directory only when a staged gem has executables' do
      skip_unless_posix_permissions
      bin = File.join(gem_home, 'bin')
      lock_dir(bin)

      expect(preflight_recovery(built_gem).recover(['sqlite3'])).to be_success

      installed.clear
      result = preflight_recovery(built_gem(executables: ['sqlite3-tool'])).recover(['sqlite3'])
      expect(result.error_kind).to eq(:gem_home_not_writable)
      expect(result.error).to start_with("#{bin} is not writable")
      expect(installed).to be_empty
    end

    it 'treats a staged package whose spec cannot be read as having no executables' do
      skip_unless_posix_permissions
      lock_dir(File.join(gem_home, 'bin'))

      expect(preflight_recovery('not a gem archive').recover(['sqlite3'])).to be_success
    end

    context 'when a newer version of the gem is installed (RubyGems then skips the plugins check)' do
      let(:plugins) { File.join(gem_home, 'plugins') }

      # Stubs what Gem::Installer#generate_plugins consults.
      def installed_sqlite3(version, platform: 'ruby')
        spec = Gem::Specification.new do |entry|
          entry.name = 'sqlite3'
          entry.version = version
          entry.platform = platform
        end
        allow(Gem::Specification).to receive(:latest_spec_for).with('sqlite3').and_return(spec)
      end

      before do
        FileUtils.mkdir_p(plugins)
        allow(File).to receive(:writable?).and_call_original
        allow(File).to receive(:writable?).with(plugins).and_return(false)
      end

      it 'does not refuse an in-process install over a read-only plugins folder' do
        installed_sqlite3('9.0')
        expect(preflight_recovery(built_gem).recover(['sqlite3'], force: true)).to be_success
      end

      it 'does not refuse a replacement that keeps the newer version (preserve_newer)' do
        installed_sqlite3('9.0')
        result = preflight_recovery(built_gem).recover(['sqlite3'], force: true, restart: true, preserve_newer: true)
        expect(result).to be_success
        expect(launcher).to have_received(:call)
      end

      it 'refuses a replacement that moves the newer version aside first' do
        installed_sqlite3('9.0')
        result = preflight_recovery(built_gem).recover(['sqlite3'], force: true, restart: true)
        expect(result.error_kind).to eq(:gem_home_not_writable)
        expect(launcher).not_to have_received(:call)
      end

      # find_all_by_name keeps only specs for this platform; latest_spec_for,
      # which RubyGems consults, counts every platform.
      it 'follows RubyGems when the newer installed version is for another platform' do
        installed_sqlite3('9.0', platform: 'java')
        expect(Gem::Specification.find_all_by_name('sqlite3')).to be_empty

        expect(preflight_recovery(built_gem).recover(['sqlite3'], force: true)).to be_success
      end

      it 'refuses when the installed version is the same, since RubyGems skips only for a newer one' do
        installed_sqlite3('1.2.3')
        result = preflight_recovery(built_gem).recover(['sqlite3'], force: true)
        expect(result.error_kind).to eq(:gem_home_not_writable)
        expect(installed).to be_empty
      end
    end

    context 'with a real read-only attribute on native Windows' do
      let(:plugins) { File.join(gem_home, 'plugins') }

      before do
        skip 'requires native Windows file attributes' unless Gem.win_platform?
        # Real RubyGems runs here, and it consults latest_spec_for itself.
        allow(Gem::Specification).to receive(:latest_spec_for).and_call_original
        FileUtils.mkdir_p(plugins)
        expect(system('attrib', '+R', plugins.tr('/', '\\'), out: File::NULL)).to be(true)
      end

      after do
        system('attrib', '-R', plugins.tr('/', '\\'), out: File::NULL) if Gem.win_platform? && File.directory?(plugins)
      end

      def real_install(name)
        gem_path = File.join(recovery_temp_dir, "#{name}-1.2.3.gem")
        File.binwrite(gem_path, built_gem(name: name))
        Gem::Installer.at(gem_path, install_dir: gem_home, ignore_dependencies: true, wrappers: false, force: true).install
      end

      # The state a player reached: attrib showed R on gems/<abi>/plugins.
      it 'is what makes RubyGems refuse the install with the reported error' do
        expect(File.writable?(plugins)).to be(false)
        expect(Gem::Specification.latest_spec_for('lich-preflight-fixture')).to be_nil

        expect { real_install('lich-preflight-fixture') }
          .to raise_error(Gem::FilePermissionError, /write permissions for the #{Regexp.escape(plugins)} directory/)
      end

      # Gem::Installer#generate_plugins returns before its check when a newer
      # version is installed; the bundle always carries a newer sqlite3.
      it 'does not stop RubyGems when a newer version of the gem is installed' do
        expect(Gem::Specification.latest_spec_for('sqlite3').version).to be > Gem::Version.new('1.2.3')

        expect { real_install('sqlite3') }.not_to raise_error
      end

      it 'refuses the repair before the helper starts, naming the folder and the attrib command' do
        result = preflight_recovery(built_gem).recover(['sqlite3'], force: true, restart: true)

        native = plugins.tr('/', '\\')
        expect(result.error_kind).to eq(:gem_home_not_writable)
        expect(result.error).to eq("#{native} is marked read-only, so gems cannot be installed. Open a Command Prompt and run: attrib -R \"#{native}\"")
        expect(launcher).not_to have_received(:call)
      end

      it 'lets the repair through once that attrib command has run' do
        expect(system('attrib', '-R', plugins.tr('/', '\\'), out: File::NULL)).to be(true)

        result = preflight_recovery(built_gem).recover(['sqlite3'], force: true, restart: true)

        expect(result).to be_success
        expect(launcher).to have_received(:call)
      end
    end

    context 'with Windows messages' do
      before { allow(Gem).to receive(:win_platform?).and_return(true) }

      it 'names a read-only plugins folder with a backslash path and the attrib command to clear it' do
        plugins = File.join(gem_home, 'plugins')
        FileUtils.mkdir_p(plugins)
        allow(File).to receive(:writable?).and_call_original
        allow(File).to receive(:writable?).with(plugins).and_return(false)

        result = preflight_recovery(built_gem).recover(['sqlite3'], force: true, restart: true)

        native = plugins.tr('/', '\\')
        expect(result.error).to eq("#{native} is marked read-only, so gems cannot be installed. Open a Command Prompt and run: attrib -R \"#{native}\"")
        expect(result.error.lines.size).to eq(1)
        expect(launcher).not_to have_received(:call)
      end

      it 'names a denied folder with a backslash path' do
        gems = File.join(gem_home, 'gems')
        FileUtils.mkdir_p(gems)
        allow(File).to receive(:open).and_call_original
        allow(File).to receive(:open).with(start_with(File.join(gems, '.lich-write-probe-')), anything).and_raise(Errno::EACCES)

        result = preflight_recovery(built_gem).recover(['sqlite3'], force: true, restart: true)

        expect(result.error_kind).to eq(:gem_home_not_writable)
        expect(result.error).to start_with("Writing to #{gems.tr('/', '\\')} was denied (EACCES)")
        expect(launcher).not_to have_received(:call)
      end
    end
  end
end
