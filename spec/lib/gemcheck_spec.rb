# spec/lib/gemcheck_spec.rb
require 'tmpdir'
require 'fileutils'
require 'benchmark'

# TEMP_DIR is referenced by GemCheck#write_log; it must exist before that
# method runs. Constants are resolved at call time (not require time),
# so defining it here in the spec is sufficient.
unless defined?(TEMP_DIR)
  TEMP_DIR = Dir.mktmpdir('lich-gemcheck-spec')
  RSpec.configure do |config|
    config.after(:suite) { FileUtils.remove_entry(TEMP_DIR) if Dir.exist?(TEMP_DIR) }
  end
end

require_relative '../../lib/gemcheck'

RSpec.describe Lich::GemCheck do
  # Declaration-provider seam: these unit tests never evaluate a Gemfile or
  # load Bundler. CI separately runs the real Bundler/RubyGems fixture lane.
  let(:bundler) { double('declaration provider', default_gemfile: 'Gemfile', default_lockfile: 'Gemfile.lock', definition: double('default declarations', groups: [:default], current_dependencies: [])) }
  before { allow(described_class).to receive(:bundler).and_return(bundler) }

  describe '.startup_groups' do
    it 'checks only default dependencies for a Windows graphical launch' do
      allow(described_class).to receive(:self_healing_supported?).and_return(true)
      expect(described_class.startup_groups([])).to eq([:default])
    end

    it 'checks only default dependencies for explicit no-GUI switches' do
      allow(described_class).to receive(:self_healing_supported?).and_return(true)
      expect(described_class.startup_groups(['--no-gui'])).to eq([:default])
      expect(described_class.startup_groups(['--no-gtk'])).to eq([:default])
    end

    it 'checks only default dependencies with unrelated arguments' do
      allow(described_class).to receive(:self_healing_supported?).and_return(true)
      expect(described_class.startup_groups(['--home=C:/Lich5'])).to eq([:default])
    end

    it 'does not add GTK on non-Windows platforms' do
      allow(described_class).to receive(:self_healing_supported?).and_return(false)
      expect(described_class.startup_groups([])).to eq([:default])
      expect(described_class.startup_groups(['--gtk'])).to eq([:default])
    end
  end

  describe '.bypass_requested?' do
    it 'is false with neither the argument nor the variable' do
      expect(described_class.bypass_requested?(['--no-gtk'], {})).to be(false)
    end

    it 'is true for the argument in any case' do
      expect(described_class.bypass_requested?(['--login', 'Char', '--Bypass-GemCheck'], {})).to be(true)
    end

    it 'does not match a longer argument that starts the same way' do
      expect(described_class.bypass_requested?(['--bypass-gemcheck=no'], {})).to be(false)
    end

    %w[1 true yes on TRUE anything].each do |value|
      it "is true when LICH_BYPASS_GEMCHECK is #{value.inspect}" do
        expect(described_class.bypass_requested?([], 'LICH_BYPASS_GEMCHECK' => value)).to be(true)
      end
    end

    ['', ' ', '0', 'false', 'No', 'OFF'].each do |value|
      it "is false when LICH_BYPASS_GEMCHECK is #{value.inspect}" do
        expect(described_class.bypass_requested?([], 'LICH_BYPASS_GEMCHECK' => value)).to be(false)
      end
    end

    it 'reads ARGV and ENV by default' do
      stub_const('ARGV', ['--bypass-gemcheck'])
      expect(described_class.bypass_requested?).to be(true)
    end
  end

  describe '.launch_args' do
    it 'drops the bypass flag, so a launch with only it still opens the default GUI launcher' do
      expect(described_class.launch_args(['--BYPASS-GEMCHECK'])).to be_empty
    end

    it 'keeps every other argument in order' do
      expect(described_class.launch_args(['--login', 'Char', '--bypass-gemcheck', '--gs3'])).to eq(['--login', 'Char', '--gs3'])
    end
  end

  describe '.bypass_flag_given?' do
    it 'sees only the argument, not the variable' do
      stub_const('ENV', { 'LICH_BYPASS_GEMCHECK' => '1' })
      expect(described_class.bypass_flag_given?([])).to be(false)
      expect(described_class.bypass_flag_given?(['--bypass-gemcheck'])).to be(true)
    end
  end

  describe '.verify! when bypassed' do
    before { described_class.startup_notes.clear }
    after { described_class.startup_notes.clear }

    { 'the argument'             => [['--bypass-gemcheck'], {}, '--bypass-gemcheck'],
      'the environment variable' => [[], { 'LICH_BYPASS_GEMCHECK' => '1' }, 'LICH_BYPASS_GEMCHECK'] }.each do |label, (argv, env, source)|
      it "checks, pins and repairs nothing for #{label}, and says so" do
        stub_const('ARGV', argv)
        stub_const('ENV', env)
        %i[configure_gemfile! verify_windows! missing_gems recover_with_bundler_consent! alert].each do |name|
          expect(described_class).not_to receive(name)
        end
        expect(Lich::DependencyRecovery).not_to receive(:new)

        expect { described_class.verify!(:default, :gtk) }.to output(/warning: Gem check bypassed \(#{source}\)/).to_stderr
        expect(described_class.startup_notes).to contain_exactly(a_string_including("Gem check bypassed (#{source})", 'GemCheck does not check, pin or repair gems'))
      end
    end

    it 'still starts when standard error cannot be written, as under rubyw' do
      stub_const('ARGV', ['--bypass-gemcheck'])
      allow($stderr).to receive(:puts).and_raise(Errno::EBADF)
      expect { described_class.verify! }.not_to raise_error
      expect(described_class.startup_notes.length).to eq(1)
    end
  end

  describe '.verify!' do
    before do
      allow(described_class).to receive(:configure_gemfile!)
      allow(described_class).to receive(:self_healing_supported?).and_return(false)
      allow(described_class).to receive(:bundler_recovery_supported?).and_return(false)
      allow(described_class).to receive(:alert)
    end

    it 'retains the non-Windows presence check without a manifest fetch' do
      allow(described_class).to receive(:missing_gems).with([:default]).and_return([])
      expect(Lich::DependencyRecovery).not_to receive(:new)
      expect(bundler).not_to receive(:setup)
      expect(described_class).not_to receive(:alert)
      expect { described_class.verify! }.not_to raise_error
    end

    it 'retains the non-Windows missing-gem alert and failure exit' do
      allow(described_class).to receive(:missing_gems).and_return(['ox'])
      expect(described_class).to receive(:alert).with(missing: ['ox'], groups: [:default])
      expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
    end

    it 'retains consented macOS Bundler recovery for default gems' do
      allow(described_class).to receive(:missing_gems).and_return(['ox'])
      allow(described_class).to receive(:bundler_recovery_supported?).and_return(true)
      result = Lich::BundlerRecovery::Result.new(log_path: '/tmp/fixture', restart_required: true)
      expect(described_class).to receive(:recover_with_bundler_consent!).with(['ox'], groups: [:default]).and_return(result)
      expect(described_class).to receive(:write_bundler_recovery_log)
      expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(0) }
    end

    it 'tells the user to rerun a one-shot command after macOS recovery, and exits 1 because it did not run' do
      stub_const('ARGV', ['--add-account', 'DOUG', 'secret'])
      # A macOS host: the rerun message names the Bundler log there.
      allow(Lich::BundlerRecovery).to receive(:supported?).and_return(true)
      allow(described_class).to receive(:missing_gems).and_return(['ox'])
      allow(described_class).to receive(:bundler_recovery_supported?).and_return(true)
      result = Lich::BundlerRecovery::Result.new(log_path: '/tmp/fixture', restart_required: true)
      allow(described_class).to receive(:recover_with_bundler_consent!).and_return(result)
      allow(described_class).to receive(:write_bundler_recovery_log)

      expect { expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) } }
        .to output(/Your command did not run\. Give the repair a minute, then run your command again\.\n.*lich5-bundler-recovery\.log/).to_stdout
    end

    {
      'a macOS Bundler preflight refusal'   => 'Xcode Command Line Tools are required to build native Ruby gems',
      'a failed macOS Bundler installation' => 'Bundler install failed (see fixture log)'
    }.each do |scenario, reason|
      it "preserves the missing gems and original reason for #{scenario}" do
        allow(described_class).to receive(:missing_gems).and_return(['sqlite3'])
        allow(described_class).to receive(:bundler_recovery_supported?).and_return(true)
        result = Lich::BundlerRecovery::Result.new(error: reason)
        expect(described_class).to receive(:recover_with_bundler_consent!).with(['sqlite3'], groups: [:default]).and_return(result)
        expect(Lich::DependencyRecovery).not_to receive(:new)
        expect(described_class).to receive(:alert) do |args|
          expect(args.fetch(:missing)).to eq(['sqlite3'])
          expect(args.fetch(:groups)).to eq([:default])
          expect(args.fetch(:error)).to be_an_instance_of(Lich::DependencyRecovery::Error)
          expect(args.fetch(:error).message).to eq(reason)
        end
        expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      end
    end

    context 'Windows accepted versions' do
      let(:dependencies) { [Gem::Dependency.new('sqlite3')] }
      let(:recovery) { instance_double(Lich::DependencyRecovery) }
      let(:policy) { instance_double(Lich::AcceptedGemPolicy) }
      let(:units) { [{ 'id' => 'sqlite3', 'members' => ['sqlite3'] }] }
      let(:plan) { Lich::DependencyRecovery::Plan.new(units: units) }
      let(:check) { Lich::AcceptedGemPolicy::Check.new(plan: plan, needed: [], specs: []) }

      before do
        allow(described_class).to receive(:self_healing_supported?).and_return(true)
        allow(described_class).to receive(:required_dependencies).and_return(dependencies)
        allow(Lich::DependencyRecovery).to receive(:new).and_return(recovery)
        allow(Lich::AcceptedGemPolicy).to receive(:new).with(recovery: recovery).and_return(policy)
        allow(policy).to receive(:check).with(dependencies).and_return(check)
        allow(policy).to receive(:activate!).with(check).and_return(true)
        allow(policy).to receive(:cached_plan).and_return(nil)
        allow(recovery).to receive(:save_accepted_manifest)
        allow(described_class).to receive(:recovery_units_approved?).and_return(true)
        allow(described_class).to receive(:write_recovery_log)
      end

      it 'always evaluates and activates accepted versions even if no gem is missing' do
        expect(described_class).not_to receive(:missing_gems)
        expect(policy).to receive(:check).with(dependencies).and_return(check)
        expect(policy).to receive(:activate!).with(check)
        expect(bundler).not_to receive(:setup)
        expect { described_class.verify! }.not_to raise_error
      end

      it 'uses requested groups when reading required declarations' do
        expect(described_class).to receive(:required_dependencies).with(%i[default gtk]).and_return(dependencies)
        described_class.verify!(:default, :gtk)
      end

      it 'requires consent and forces the complete planned repair before restarting' do
        check.needed = ['sqlite3']
        expect(described_class).to receive(:recovery_units_approved?).with(units, [:default], needed: ['sqlite3']).and_return(true)
        expect(recovery).to receive(:recover).with(['sqlite3'], force: true, plan: plan, restart: true, preserve_newer: true)
                                             .and_return(Lich::DependencyRecovery::Result.new(installed_gems: [], restart_required: true))
        allow(described_class).to receive(:installed_names).with(['sqlite3']).and_return(['sqlite3'])
        expect(described_class).to receive(:write_recovery_log).with(missing: ['sqlite3'], groups: [:default], units: units, version_repairs: ['sqlite3'])
        expect(policy).not_to receive(:activate!)
        expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(0) }
      end

      it 'asks for a rerun of a one-shot command after scheduling the repair, and exits 1' do
        stub_const('ARGV', ['-cem', 'enhanced', '-mp', 'master-pw-fixture'])
        check.needed = ['sqlite3']
        allow(recovery).to receive(:recover).and_return(Lich::DependencyRecovery::Result.new(installed_gems: [], restart_required: true))

        expect { expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) } }
          .to output(/Your command did not run/).to_stdout
      end

      it 'preserves the staging timeout type through Windows startup failure reporting' do
        check.needed = ['sqlite3']
        allow(recovery).to receive(:recover).and_return(Lich::DependencyRecovery::Result.new(installed_gems: [], error: 'staging timed out', error_kind: :timeout))
        expect(described_class).to receive(:alert) do |**args|
          expect(args.fetch(:error)).to be_a(Lich::DependencyRecovery::StagingTimeoutError)
        end
        expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      end

      it 'preserves the unwritable gem home type through Windows startup failure reporting' do
        check.needed = ['sqlite3']
        allow(recovery).to receive(:recover).and_return(
          Lich::DependencyRecovery::Result.new(installed_gems: [], error: 'C:\\gems\\plugins is marked read-only', error_kind: :gem_home_not_writable)
        )
        expect(described_class).to receive(:alert) do |**args|
          expect(args.fetch(:error)).to be_a(Lich::DependencyRecovery::GemHomeNotWritableError)
          expect(args.fetch(:error).message).to eq('C:\\gems\\plugins is marked read-only')
        end
        expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      end

      it 'does not repair or continue when consent is refused' do
        check.needed = ['sqlite3']
        allow(described_class).to receive(:recovery_units_approved?).and_return(false)
        expect(recovery).not_to receive(:recover)
        expect(policy).not_to receive(:activate!)
        expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      end

      it 'fails closed on an unavailable or invalid accepted manifest' do
        allow(policy).to receive(:check).and_raise(Lich::DependencyRecovery::Error, 'manifest unavailable')
        expect(described_class).to receive(:alert) { |**args| expect(args.fetch(:error).message).to include('manifest unavailable') }
        expect(recovery).not_to receive(:recover)
        expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      end

      context 'when the accepted manifest has no target for this runtime' do
        let(:unsupported) { Lich::AcceptedGemPolicy::UnsupportedRuntimeError.new('manifest has no target for Ruby 4.0 on aarch64-mingw-ucrt') }

        before { allow(policy).to receive(:check).and_raise(unsupported) }

        it 'starts without enforcement when no declared gem is missing' do
          expect(described_class).to receive(:missing_gems).with([:default]).and_return([])
          expect(described_class).not_to receive(:alert)
          expect(policy).not_to receive(:activate!)
          expect(recovery).not_to receive(:recover)
          expect { described_class.verify! }.not_to raise_error
        end

        it 'checks the requested groups' do
          expect(described_class).to receive(:missing_gems).with(%i[default gtk]).and_return([])
          described_class.verify!(:default, :gtk)
        end

        it 'reports missing gems without attempting a repair' do
          allow(described_class).to receive(:missing_gems).and_return(['ox'])
          expect(recovery).not_to receive(:recover)
          expect(described_class).not_to receive(:recovery_units_approved?)
          expect(described_class).to receive(:alert).with(missing: ['ox'], groups: [:default], error: unsupported)
          expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
        end
      end

      context 'when the accepted manifest cannot be fetched' do
        let(:offline) { Lich::AcceptedGemPolicy::AcquisitionError.new('OpenURI::HTTPError: 618 jwt:expired') }

        before { described_class.startup_notes.clear }
        after { described_class.startup_notes.clear }

        it 'saves the live manifest only after its accepted versions activate' do
          expect(policy).to receive(:activate!).with(check).ordered
          expect(recovery).to receive(:save_accepted_manifest).with(plan).ordered
          described_class.verify!
        end

        it 'does not save a manifest whose activation fails' do
          allow(policy).to receive(:activate!).and_raise(Lich::AcceptedGemPolicy::Error, 'sqlite3 activated a different version')
          allow(described_class).to receive(:alert)
          expect(recovery).not_to receive(:save_accepted_manifest)
          expect { described_class.verify! }.to raise_error(SystemExit)
        end

        it 'does not save a manifest that startup rejects or that needs a repair' do
          allow(policy).to receive(:check).and_raise(Lich::AcceptedGemPolicy::CoverageError, 'not covered')
          allow(described_class).to receive(:alert)
          expect(recovery).not_to receive(:save_accepted_manifest)
          expect { described_class.verify! }.to raise_error(SystemExit)

          allow(policy).to receive(:check).and_return(check)
          check.needed = ['sqlite3']
          allow(recovery).to receive(:recover).and_return(Lich::DependencyRecovery::Result.new(installed_gems: [], restart_required: true))
          expect { described_class.verify! }.to raise_error(SystemExit)
        end

        it 'keeps the saved manifest beside Lich data' do
          stub_const('DATA_DIR', '/lich/data')
          expect(Lich::DependencyRecovery).to receive(:new)
            .with(hash_including(manifest_cache_path: File.join('/lich/data', Lich::DependencyRecovery::MANIFEST_CACHE_FILENAME)))
            .and_return(recovery)
          described_class.verify!
        end

        context 'with no usable saved copy' do
          before do
            allow(policy).to receive(:check).and_raise(offline)
            allow(policy).to receive(:cached_plan).and_return(nil)
          end

          it 'starts without enforcement when no declared gem is missing, and notes it' do
            expect(described_class).to receive(:missing_gems).with([:default]).and_return([])
            expect(described_class).not_to receive(:alert)
            expect(policy).not_to receive(:activate!)
            expect(recovery).not_to receive(:recover)
            expect { described_class.verify! }.not_to raise_error
            expect(described_class.startup_notes).to contain_exactly(a_string_including('618 jwt:expired', 'without checking accepted gem versions'))
          end

          it 'reports missing gems with the fetch failure and attempts no repair' do
            allow(described_class).to receive(:missing_gems).and_return(['ox'])
            expect(recovery).not_to receive(:recover)
            expect(described_class).not_to receive(:recovery_units_approved?)
            expect(described_class).to receive(:alert).with(missing: ['ox'], groups: [:default], error: offline)
            expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
          end
        end

        context 'with a saved copy' do
          let(:cached) do
            Lich::DependencyRecovery::Plan.new(units: units, source: :cached, fetched_at: '2026-11-30T12:00:00Z',
                                               acquisition_error: 'OpenURI::HTTPError: 618 jwt:expired')
          end

          before { allow(policy).to receive(:cached_plan).and_return(cached) }

          it 'enforces and activates the saved accepted versions, and notes it' do
            expect(described_class).not_to receive(:missing_gems)
            expect(policy).to receive(:activate!).with(check)
            expect { described_class.verify! }.not_to raise_error
            expect(described_class.startup_notes).to contain_exactly(a_string_including('618 jwt:expired', 'against the copy saved 2026-11-30T12:00:00Z'))
          end

          it 'fails closed on missing coverage in a saved copy for this Lich version, and notes the saved copy' do
            allow(policy).to receive(:check).and_raise(Lich::AcceptedGemPolicy::CoverageError, 'not covered')
            expect(described_class).to receive(:alert) do |**args|
              expect(args.fetch(:error)).to be_a(Lich::AcceptedGemPolicy::CoverageError)
              expect(described_class.startup_notes).to contain_exactly(a_string_including('618 jwt:expired', 'copy saved 2026-11-30T12:00:00Z'))
            end
            expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
          end

          it 'writes the outage and the saved copy into the failure log when its check raises' do
            stub_const('RUBY_PLATFORM', 'x64-mingw-ucrt')
            allow(policy).to receive(:check).and_raise(Lich::AcceptedGemPolicy::RubyTooOldError.new('4.0.10', '4.0.9'))
            allow(described_class).to receive(:alert).and_call_original
            allow(described_class).to receive(:alert_windows)
            allow(described_class).to receive(:write_log).and_call_original
            log = File.join(TEMP_DIR, described_class::LOG_FILENAME)
            FileUtils.rm_f(log)
            expect { described_class.verify! }.to raise_error(SystemExit)
            expect(File.read(log)).to include('RubyTooOldError', '618 jwt:expired', 'copy saved 2026-11-30T12:00:00Z')
          end

          it 'stops without a repair when the saved copy needs one' do
            allow(policy).to receive(:check).and_raise(offline)
            expect(described_class).not_to receive(:missing_gems)
            expect(described_class).not_to receive(:recovery_units_approved?)
            expect(recovery).not_to receive(:recover)
            expect(described_class).to receive(:alert) { |**args| expect(args.fetch(:error)).to be(offline) }
            expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
          end
        end
      end

      it 'still fails closed on an invalid policy even when no gem is missing' do
        allow(policy).to receive(:check).and_raise(Lich::AcceptedGemPolicy::InvalidPolicyError, 'duplicate targets')
        allow(described_class).to receive(:missing_gems).and_return([])
        expect(described_class).to receive(:alert) { |**args| expect(args.fetch(:error)).to be_a(Lich::AcceptedGemPolicy::InvalidPolicyError) }
        expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      end

      it 'fails closed when reading declarations fails instead of accepting an empty missing list' do
        allow(described_class).to receive(:required_dependencies).and_raise(Lich::DependencyRecovery::Error, 'invalid Gemfile')
        expect(described_class).to receive(:alert) { |**args| expect(args.fetch(:error).message).to include('invalid Gemfile') }
        expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      end

      context 'with a package minimum' do
        let(:package) { { 'name' => 'sqlite3', 'version' => '2.10.2', 'minimum' => '2.10.1', 'filename' => 'sqlite3-2.10.2.gem', 'sha256' => "sha256:#{'a' * 64}" } }
        let(:units) { [{ 'id' => 'sqlite3', 'members' => ['sqlite3'], 'install_order' => ['sqlite3'], 'packages' => [package] }] }
        let(:plan) { Lich::DependencyRecovery::Plan.new(units: units, target: { 'platform' => Gem::Platform.local.to_s, 'contract' => { 'ruby_inventory' => { 'gems' => {} } } }) }
        let(:installed) { {} }
        let(:loaded) { {} }
        let(:policy) { Lich::AcceptedGemPolicy.new(recovery: recovery, find_specs: ->(name) { installed.fetch(name, []) }, loaded_specs: loaded) }
        let(:log) { File.join(TEMP_DIR, described_class::LOG_FILENAME) }

        def installed_spec(name, version, dependencies = {})
          Gem::Specification.new do |item|
            item.name = name
            item.version = version
            dependencies.each { |child, requirement| item.add_runtime_dependency(child, requirement) }
          end.tap do |result|
            activated = loaded
            result.define_singleton_method(:activate) { activated[name] = self; true }
          end
        end

        before do
          allow(recovery).to receive(:policy_plan).and_return(plan)
          allow(policy).to receive(:check).and_call_original
          allow(policy).to receive(:activate!).and_call_original
          FileUtils.rm_f(log)
          described_class.startup_notes.clear
        end

        def flushed
          [].tap { |messages| described_class.flush_startup_notes { |message| messages << message } }
        end

        it 'starts on a recommended-only gap with no dialog or repair and notes it for the Lich log' do
          installed['sqlite3'] = [installed_spec('sqlite3', '2.10.1')]
          expect(described_class).not_to receive(:alert)
          expect(described_class).not_to receive(:recovery_units_approved?)
          expect(described_class).not_to receive(:show_notice)
          expect(recovery).not_to receive(:recover)
          expect { described_class.verify! }.not_to raise_error
          expect(loaded.fetch('sqlite3').version.to_s).to eq('2.10.1')
          entry = flushed.join("\n")
          expect(entry).to start_with('info: Lich5 GemCheck recommended update')
          expect(entry).to include('- sqlite3: installed 2.10.1, accepted 2.10.2 (minimum 2.10.1), sqlite3 gem')
        end

        it 'never writes the missing-gems log on a start that continues' do
          installed['sqlite3'] = [installed_spec('sqlite3', '2.10.1')]
          3.times do
            loaded.clear
            described_class.verify!
          end
          expect(File.exist?(log)).to be(false)
          expect(flushed.length).to eq(3)
        end

        it 'notes the recommended update again on every start, since each start has its own Lich log' do
          installed['sqlite3'] = [installed_spec('sqlite3', '2.10.1')]
          described_class.verify!
          expect(flushed.length).to eq(1)
          loaded.clear
          described_class.verify!
          expect(flushed.length).to eq(1)
          expect(flushed).to eq([])
        end

        it 'notes RubyInstaller gems started below their floor on an older Ruby' do
          plan.target['contract']['ruby_inventory'] = { 'ruby_version' => '4.0.9', 'gems' => {} }
          installed['sqlite3'] = [installed_spec('sqlite3', '2.10.2')]
          relaxed = [{ name: 'openssl', floor: Gem::Version.new('4.0.2'), installed: [Gem::Version.new('4.0.0')], active: nil, requirement: Gem::Requirement.default }]
          allow(policy).to(receive(:check).and_wrap_original { |original, *args| original.call(*args).tap { |result| result.relaxed_floors = relaxed } })
          expect(described_class).not_to receive(:alert)
          described_class.verify!
          entry = flushed.join("\n")
          expect(entry).to include("Started on Ruby #{RUBY_VERSION}, older than Ruby 4.0.9, which Ruby4Lich5 currently ships.", '- openssl: installed 4.0.0, floor 4.0.2')
          expect(File.exist?(log)).to be(false)
        end

        it 'stops a Ruby older than the minimum with the Ruby to install' do
          error = Lich::AcceptedGemPolicy::RubyTooOldError.new('4.0.9', '4.0.5')
          body = described_class.build_alert_body([], error)
          expect(body).to include('needs Ruby 4.0.9 or newer; this is Ruby 4.0.5', 'Install Ruby4Lich5 with Ruby 4.0.9')
          expect(body).not_to include('Underlying error')
        end

        it 'writes no recommended note when the accepted version is installed' do
          installed['sqlite3'] = [installed_spec('sqlite3', '2.10.1'), installed_spec('sqlite3', '2.10.2')]
          described_class.verify!
          expect(flushed).to eq([])
          expect(File.exist?(log)).to be(false)
          expect(loaded.fetch('sqlite3').version.to_s).to eq('2.10.2')
        end

        context 'when the start stops after GemCheck queued a note' do
          before do
            allow(described_class).to receive(:alert).and_call_original
            %i[alert_windows alert_macos alert_linux].each { |name| allow(described_class).to receive(name) }
            installed['sqlite3'] = [installed_spec('sqlite3', '2.10.1')]
          end

          def expect_note_in_missing_gems_log
            contents = File.read(log)
            expect(contents).to include("  Noted earlier in this start:\n    info: Lich5 GemCheck recommended update")
            expect(contents).to include('      - sqlite3: installed 2.10.1, accepted 2.10.2 (minimum 2.10.1), sqlite3 gem')
            expect(contents.scan('recommended update').length).to eq(1)
            expect(flushed).to eq([])
          end

          it 'writes the note into the failure entry when a later init.rb alert stops the start' do
            described_class.verify!
            described_class.alert(missing: ['gtk3'], groups: [:gtk], error: LoadError.new('cannot load such file -- gtk3'))
            expect_note_in_missing_gems_log
          end

          it 'writes the note into the failure entry when activation raises' do
            allow(policy).to receive(:activate!).and_raise(Lich::DependencyRecovery::Error, 'activation failed')
            expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
            expect(File.read(log)).to include('activation failed')
            expect_note_in_missing_gems_log
          end
        end

        it 'runs one consented repair of the whole unit when a needed member shares it with a recommended one' do
          units.first['members'] << 'closure'
          units.first['install_order'].unshift('closure')
          units.first['packages'] << { 'name' => 'closure', 'version' => '1.0', 'filename' => 'closure-1.0.gem', 'sha256' => "sha256:#{'b' * 64}" }
          installed['sqlite3'] = [installed_spec('sqlite3', '2.10.1', 'closure' => '>= 1')]
          expect(described_class).to receive(:recovery_units_approved?).once.with(units, [:default], needed: ['closure']).and_return(true)
          expect(recovery).to receive(:recover).once do |names, force:, plan:, restart:, preserve_newer:|
            expect(names).to eq(['closure'])
            expect([force, restart, preserve_newer]).to eq([true, true, true])
            expect(plan.units).to eq(units)
            Lich::DependencyRecovery::Result.new(installed_gems: [], restart_required: true)
          end
          expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(0) }
          expect(flushed).to eq([])
        end
      end

      it 'reports an unwritable runtime instead of continuing after a failed repair' do
        check.needed = ['sqlite3']
        allow(recovery).to receive(:recover).and_return(Lich::DependencyRecovery::Result.new(error: 'Cannot write Gem.dir'))
        expect(described_class).to receive(:alert) { |**args| expect(args.fetch(:error).message).to include('Cannot write Gem.dir') }
        expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      end
    end
  end

  describe '.recovery_units_approved?' do
    let(:unit) { { 'id' => 'sqlite3', 'members' => ['sqlite3'] } }

    it 'logs and warns when native consent UI is unavailable' do
      allow(described_class).to receive(:confirm_recovery_units).with([unit]).and_return(:unavailable)
      expect(described_class).to receive(:report_consent_failure)
        .with([unit], [:default], 'user consent not available', needed: nil)

      expect(described_class.recovery_units_approved?([unit], [:default])).to be(false)
    end

    it 'requires one approval covering every planned unit before downloading any artifact' do
      second = { 'id' => 'gtk3-runtime', 'members' => %w[glib2 gtk3] }
      expect(described_class).to receive(:confirm_recovery_units).with([unit, second]).and_return(:approved)

      expect(described_class.recovery_units_approved?([unit, second], [:default])).to be(true)
    end

    it 'logs a timeout distinctly from a declined or unavailable prompt' do
      allow(described_class).to receive(:confirm_recovery_units).with([unit]).and_return(:timed_out)
      expect(described_class).to receive(:report_consent_failure)
        .with([unit], [:default], 'user consent timed out', needed: nil)

      expect(described_class.recovery_units_approved?([unit], [:default])).to be(false)
    end

    it 'reports only the packages the accepted-version repair needs, not every unit member' do
      gtk = { 'id' => 'gtk3-runtime', 'members' => %w[cairo glib2 gtk3] }
      allow(described_class).to receive(:confirm_recovery_units).and_return(:timed_out)
      expect(described_class).to receive(:report_consent_failure)
        .with([gtk], [:default], 'user consent timed out', needed: %w[gtk3])

      expect(described_class.recovery_units_approved?([gtk], [:default], needed: %w[gtk3])).to be(false)
    end
  end

  # A start whose repair prompt was not approved must say why nothing was
  # installed, and must not call installed gems that only need a version
  # repair "not installed" (Windows ARM64 soak report, Ruby4Lich5 #62).
  describe '.consent_failure_notice' do
    before do
      allow(described_class).to receive(:installed_versions).and_return([])
      allow(described_class).to receive(:installed_versions).with('gtk3').and_return([Gem::Version.new('4.3.6')])
      allow(described_class).to receive(:installed_versions).with('ox').and_return([Gem::Version.new('2.14.28')])
    end

    it 'names a timed-out prompt and separates version repairs from missing gems' do
      notice = described_class.consent_failure_notice('user consent timed out', %w[gtk3 ox sqlite3], version_repairs: %w[gtk3 ox])
      expect(notice).to start_with('The gem repair prompt was not answered within 2 minutes, so nothing was installed.')
      expect(notice).to include("Not installed: sqlite3\n", 'Installed, but need a version repair: gtk3, ox')
      expect(notice).to end_with("Details: #{File.join(TEMP_DIR, described_class::LOG_FILENAME)}")
      expect(notice).not_to include('not installed. Exiting')
    end

    # init.rb's sqlite3/gtk3 load-failure repair reinstalls an installed gem
    # at the same version (#1480), so it must not be called a version repair.
    it 'calls an installed gem a repair, not a version repair, unless the accepted-version check said so' do
      notice = described_class.consent_failure_notice('user consent timed out', %w[gtk3 sqlite3])
      expect(notice).to include('Not installed: sqlite3', 'Installed, but need a repair: gtk3')
      expect(notice).not_to include('version repair')
    end

    it 'uses the timeout of the prompt that was shown' do
      expect(described_class.consent_failure_notice('user consent timed out', %w[sqlite3], timeout: 90))
        .to start_with('The gem repair prompt was not answered within 90 seconds')
      expect(described_class.consent_failure_notice('user consent timed out', %w[sqlite3], timeout: 60))
        .to start_with('The gem repair prompt was not answered within 1 minute,')
    end

    it 'names a declined and an unavailable prompt, and omits empty lists' do
      declined = described_class.consent_failure_notice('user declined installation', %w[gtk3], version_repairs: %w[gtk3])
      expect(declined).to start_with('The gem repair was declined').and include('version repair: gtk3')
      expect(declined).not_to include('Not installed')
      unavailable = described_class.consent_failure_notice('user consent not available', %w[sqlite3])
      expect(unavailable).to start_with('Lich could not show the gem repair prompt').and include('Not installed: sqlite3')
      expect(unavailable).not_to include('version repair')
    end

    it 'shows the notice and logs the same packages when an accepted-version repair is not approved' do
      expect(described_class).to receive(:write_log)
        .with(missing: %w[gtk3], groups: [:default], error: an_instance_of(described_class::ConsentError), version_repairs: %w[gtk3])
      expect(described_class).to receive(:show_notice).with(a_string_including('not answered within 2 minutes', 'version repair: gtk3'))
      described_class.report_consent_failure([{ 'members' => %w[cairo gtk3] }], [:default], 'user consent timed out', needed: %w[gtk3])
    end

    it 'labels no version repair when the repair is not from the accepted-version check' do
      expect(described_class).to receive(:write_log)
        .with(missing: %w[gtk3], groups: [:gtk], error: an_instance_of(described_class::ConsentError), version_repairs: [])
      expect(described_class).to receive(:show_notice) do |body|
        expect(body).to include('Installed, but need a repair: gtk3')
        expect(body).not_to include('version repair')
      end
      described_class.report_consent_failure([{ 'members' => %w[gtk3] }], [:gtk], 'user declined installation')
    end

    it 'gives the macOS Bundler prompt the same notice, with its own timeout' do
      stub_const("#{described_class}::BUNDLER_RECOVERY_TIMEOUT_SECONDS", 90)
      allow(described_class).to receive(:write_log)
      expect(described_class).to receive(:show_notice) do |body|
        expect(body).to start_with('The gem repair prompt was not answered within 90 seconds')
        expect(body).to include('Not installed: sqlite3')
        expect(body).not_to include('not installed. Exiting')
      end
      described_class.report_bundler_consent_failure(%w[sqlite3], [:default], 'user consent timed out')
    end
  end

  describe '.build_recovery_prompt' do
    it 'uses real line breaks between the explanatory sentence and the question' do
      stub_const('ARGV', ['--login', 'Doug'])
      unit = { 'id' => 'ox', 'members' => ['ox'] }

      expect(described_class.build_recovery_prompt([unit]))
        .to include("restarts Lich before continuing.\n\nInstall now?")
    end

    it 'tells a one-shot command that Lich exits and the command must be run again, not that Lich restarts' do
      stub_const('ARGV', ['-cmp', 'old', 'new'])
      unit = { 'id' => 'ox', 'members' => ['ox'] }

      prompt = described_class.build_recovery_prompt([unit])

      expect(prompt).to include("exits Lich; run your command again when it finishes.\n\nInstall now?")
      expect(prompt).not_to include('restarts Lich')
    end
  end

  describe '.relaunch_after_repair?' do
    it 'relaunches a session or a bare launch' do
      [[], ['--login', 'Doug'], ['--login', 'Doug', '--session-info']].each do |argv|
        stub_const('ARGV', argv)
        expect(described_class.relaunch_after_repair?).to be(true), argv.inspect
      end
    end

    it 'does not relaunch a one-shot command' do
      [['-aa', 'DOUG'], ['--active-sessions'], ['--session-info', 'Doug']].each do |argv|
        stub_const('ARGV', argv)
        expect(described_class.relaunch_after_repair?).to be(false), argv.inspect
      end
    end

    {
      'the Windows accepted-version repair' => :windows,
      'a consented Windows repair'          => :consent,
      'a consented macOS Bundler repair'    => :bundler
    }.each do |path, kind|
      it "is what #{path} hands to its recovery object" do
        stub_const('ARGV', ['-cmp', 'old', 'new'])
        stub_const('LICH_DIR', Dir.pwd) unless defined?(LICH_DIR)
        stop = Class.new(StandardError)
        if kind == :bundler
          expect(Lich::BundlerRecovery).to receive(:new).with(hash_including(relaunch: false)).and_raise(stop)
          expect { described_class.recover_with_bundler_consent!(['ox']) }.to raise_error(stop)
        else
          expect(Lich::DependencyRecovery).to receive(:new).with(hash_including(relaunch: false)).and_raise(stop)
          call = kind == :windows ? -> { described_class.verify_windows!([:default]) } : -> { described_class.recover_with_consent!(['ox']) }
          expect { call.call }.to raise_error(stop)
        end
      end
    end
  end

  # #2408: the relaunch a gem repair schedules is written into the helper's
  # payload (kept on disk when a Windows replacement fails) and put on the
  # relaunched process's command line, so it must never hold a password.
  describe '.relaunch_arguments' do
    # Every form a password can take on Lich's command line, each with its
    # own fixture value so a failure names the form that leaked.
    secret_forms = {
      '--password=VALUE'        => ['--password=pw-eq-fixture'],
      '--Password=VALUE'        => ['--Password=pw-case-fixture'],
      '--master-password=VALUE' => ['--master-password=mp-eq-fixture'],
      '--password VALUE'        => ['--password', 'pw-space-fixture'],
      '--master-password VALUE' => ['--master-password', 'mp-space-fixture'],
      '-mp VALUE'               => ['-mp', 'mp-short-fixture'],
      '--password -VALUE'       => ['--password', '-pw-dash-fixture'],
      '--password= VALUE'       => ['--password=', 'pw-gap-fixture']
    }
    secrets = %w[pw-eq-fixture pw-case-fixture mp-eq-fixture pw-space-fixture mp-space-fixture mp-short-fixture
                 -pw-dash-fixture pw-gap-fixture]
    session = ['--login', 'Char', '--gemstone', '--without-frontend', '--detachable-client=0']
    session_with_secrets = ['--login', 'Char', '--gemstone'] + secret_forms.values.flatten + ['--without-frontend', '--detachable-client=0']

    # @param text [String] payload, log or command-line text
    # @return [Array<String>] the fixture secrets that appear in it
    define_method(:leaked) { |text| secrets.select { |secret| text.include?(secret) } }

    secret_forms.each do |form, args|
      it "relaunches a session without #{form} and with everything else it was started with" do
        stub_const('ARGV', ['--login', 'Char', *args, '--gemstone'])

        expect(described_class.relaunch_arguments).to eq(['--login', 'Char', '--gemstone'])
      end
    end

    it 'keeps the option after a password flag that was given no value' do
      stub_const('ARGV', ['--password', '--login', 'Char', '--gemstone'])

      expect(described_class.relaunch_arguments).to eq(['--login', 'Char', '--gemstone'])
    end

    it 'relaunches a bare launch with no arguments, and nothing for a one-shot command' do
      stub_const('ARGV', [])
      expect(described_class.relaunch_arguments).to eq([])

      stub_const('ARGV', ['-aa', 'ACCOUNT', '--password=pw-eq-fixture'])
      expect(described_class.relaunch_arguments).to be(false)
    end

    it 'leaves ARGV itself alone' do
      stub_const('ARGV', session_with_secrets.map(&:dup))

      described_class.relaunch_arguments

      expect(ARGV).to eq(session_with_secrets)
    end

    {
      'the Windows accepted-version repair' => :windows,
      'a consented Windows repair'          => :consent,
      'a consented macOS Bundler repair'    => :bundler
    }.each do |path, kind|
      it "is what #{path} hands to its recovery object for a session" do
        stub_const('ARGV', session_with_secrets)
        stub_const('LICH_DIR', Dir.pwd) unless defined?(LICH_DIR)
        stop = Class.new(StandardError)
        recovery_class = kind == :bundler ? Lich::BundlerRecovery : Lich::DependencyRecovery
        expect(recovery_class).to receive(:new).with(hash_including(relaunch: session)).and_raise(stop)
        call = { windows: -> { described_class.verify_windows!([:default]) },
                 consent: -> { described_class.recover_with_consent!(['ox']) },
                 bundler: -> { described_class.recover_with_bundler_consent!(['ox']) } }.fetch(kind)

        expect { call.call }.to raise_error(stop)
      end
    end

    context 'through a real Windows native replacement' do
      let(:gem_home) { Dir.mktmpdir('lich-2408-gems') }
      let(:temp_dir) { Dir.mktmpdir('lich-2408-temp') }
      let(:manifest_url) { 'https://example.test/R4L5-gem-manifest.json' }
      let(:artifact_url) { 'https://example.test/ox.gem' }
      let(:body) { 'native gem payload that is not a real gem' }
      let(:payload_paths) { [] }
      let(:popups) { [] }

      after { [gem_home, temp_dir].each { |dir| FileUtils.remove_entry(dir) if Dir.exist?(dir) } }

      before do
        filename = "ox-1.2.3-#{Gem::Platform.local}.gem"
        digest = "sha256:#{Digest::SHA256.hexdigest(body)}"
        unit = { 'id' => 'ox', 'members' => ['ox'],
                 'artifact' => { 'url' => artifact_url, 'filename' => filename, 'sha256' => digest, 'archive' => 'gem' },
                 'packages' => [{ 'name' => 'ox', 'version' => '1.2.3', 'filename' => filename, 'sha256' => digest }],
                 'install_order' => ['ox'] }
        manifest = JSON.generate('schema' => 1, 'targets' => [{ 'ruby_abi' => RUBY_VERSION.split('.').first(2).join('.'),
                                                                'platform' => Gem::Platform.local.to_s, 'units' => [unit] }])
        artifacts = { manifest_url => manifest, artifact_url => body }
        captured = payload_paths
        # GemCheck builds the recovery object and chooses its relaunch; only
        # the network, the gem directories and the detached helper are swapped
        # for test seams.
        allow(Lich::DependencyRecovery).to receive(:new).and_wrap_original do |original, **options|
          original.call(**options, manifest_url: manifest_url, gem_home: gem_home, temp_dir: temp_dir,
                                   http_get: ->(url) { artifacts.fetch(url) }, helper_launcher: ->(path) { captured << path })
        end
        allow(described_class).to receive(:recovery_units_approved?).and_return(true)
        allow(described_class).to receive(:write_recovery_log)
        allow(Gem::Specification).to receive(:find_all_by_name).and_return([])
        allow(Gem::Specification).to receive(:reset)
        allow(Gem).to receive(:clear_paths)
        stub_const('ARGV', session_with_secrets)
      end

      # Schedules the replacement as a Windows session would, returning the
      # payload file the helper is handed.
      def schedule_replacement
        allow(Gem).to receive(:win_platform?).and_return(true)
        result = described_class.recover_with_consent!(['ox'])
        expect(result.restart_required).to be(true)
        payload_paths.fetch(0)
      end

      it 'writes a payload without any password that still relaunches the session' do
        payload_path = schedule_replacement
        written = File.read(payload_path)

        expect(leaked(written)).to be_empty
        expect(JSON.parse(written).fetch('restart')).to include('argv' => session)
      end

      [true, false].each do |windows|
        it "leaves no password on disk or in the diagnostics after a failed replacement (helper on #{windows ? 'Windows' : 'another platform'})" do
          payload_path = schedule_replacement
          allow(Gem).to receive(:win_platform?).and_return(windows)
          allow_any_instance_of(Lich::DependencyRecovery).to receive(:wait_for_parent_exit)
          allow(Lich::DependencyRecovery).to receive(:require).and_call_original
          allow(Lich::DependencyRecovery).to receive(:require).with('win32ole').and_return(true)
          shown = popups
          shell = Class.new { define_method(:initialize) { |_name| nil } }
          shell.define_method(:Popup) { |message, *_rest| shown << message }
          stub_const('WIN32OLE', shell)
          expect(Process).not_to receive(:spawn)

          expect(Lich::DependencyRecovery.run_windows_replacement(payload_path)).to be(false)

          # The failure path keeps the work directory, payload included, on
          # purpose; what it keeps must not hold a password.
          expect(File).to exist(payload_path)
          log = File.join(temp_dir, 'lich5-missing-gems.log')
          # A real replacement failure (the staged file is not a gem), not a
          # payload the helper rejected before starting.
          expect(File.read(log)).to include('Lich5 native gem replacement failure', 'Gem::Package::FormatError')
          kept = Dir.glob(File.join(temp_dir, '**', '*'), File::FNM_DOTMATCH).select { |file| File.file?(file) }
          kept.each { |file| expect(leaked(File.binread(file))).to be_empty, file }
          expect(popups.size).to eq(windows ? 1 : 0)
          popups.each { |message| expect(leaked(message)).to be_empty }
        end
      end
    end

    it 'writes a macOS promotion payload without any password that still relaunches the session' do
      stub_const('ARGV', session_with_secrets)
      written = nil
      Dir.mktmpdir('lich-2408-macos') do |lich_dir|
        stub_const('LICH_DIR', lich_dir)
        File.write(File.join(lich_dir, 'Gemfile'), "source 'https://rubygems.org'\n")
        allow(Lich::BundlerRecovery).to receive(:new).and_wrap_original do |original, **options|
          # Reads the payload, then removes the work directory under TEMP_DIR
          # as the detached helper would.
          helper = lambda do |path|
            written = File.read(path)
            FileUtils.rm_rf(File.dirname(path))
          end
          original.call(**options, gem_home: File.join(lich_dir, 'gems'), helper_launcher: helper)
        end
        allow_any_instance_of(Lich::BundlerRecovery).to receive(:preflight).and_return(nil)
        allow_any_instance_of(Lich::BundlerRecovery).to receive(:promotion_packages)
          .and_return([{ 'name' => 'ox', 'version' => '2.14.28', 'full_name' => 'ox-2.14.28', 'path' => '/verified/ox.gem' }])
        allow(described_class).to receive(:confirm_bundler_recovery).and_return(:approved)
        allow(Open3).to receive(:capture3).and_return(['installed', '', instance_double(Process::Status, success?: true)])

        expect(described_class.recover_with_bundler_consent!(['ox'])).to be_success
      end

      expect(leaked(written)).to be_empty
      expect(JSON.parse(written).fetch('restart')).to include('argv' => session)
    end
  end

  describe '.confirm_windows' do
    it 'maps the bounded WScript timeout result to a fail-closed outcome' do
      expect(described_class).to receive(:windows_popup)
        .with('consent', 4 + 32).and_return(-1)

      expect(described_class.confirm_windows('consent')).to eq(:timed_out)
    end

    it 'maps Yes and No result codes to approval and decline' do
      allow(described_class).to receive(:windows_popup).with('consent', 4 + 32).and_return(6)
      expect(described_class.confirm_windows('consent')).to eq(:approved)

      allow(described_class).to receive(:windows_popup).with('consent', 4 + 32).and_return(7)
      expect(described_class.confirm_windows('consent')).to eq(:declined)
    end
  end

  describe '.confirm_recovery_units' do
    it 'does not offer recovery consent on unsupported platforms' do
      allow(described_class).to receive(:self_healing_supported?).and_return(false)
      expect(described_class).not_to receive(:confirm_windows)

      expect(described_class.confirm_recovery_units([])).to eq(:unavailable)
    end
  end

  describe 'Windows notices' do
    let(:shell) { double('WScript.Shell') }

    before do
      stub_const('WIN32OLE', Class.new)
      allow(described_class).to receive(:require).with('win32ole').and_return(true)
      allow(WIN32OLE).to receive(:new).with('WScript.Shell').and_return(shell)
    end

    it 'bounds informational notices' do
      expect(shell).to receive(:Popup)
        .with('notice', described_class::CONSENT_TIMEOUT_SECONDS, described_class::TITLE, 64)

      described_class.notice_windows('notice')
    end

    it 'waits for the release-page alert and opens the URL only after OK' do
      expect(shell).to receive(:Popup)
        .with("alert\nClick OK to open the download page.", described_class::ALERT_TIMEOUT_SECONDS,
              described_class::TITLE, 1 + 64).and_return(1)
      expect(shell).to receive(:Run).with(described_class::RELEASE_URL)

      described_class.alert_windows('alert')
    end

    it 'does not open the release page when Cancel is selected' do
      allow(shell).to receive(:Popup).and_return(2)
      expect(shell).not_to receive(:Run)

      described_class.alert_windows('alert')
    end
  end

  describe '.macos_dialog_body' do
    it 'preserves multiline body content as AppleScript return expressions' do
      expect(described_class.macos_dialog_body("first\nsecond")).to eq('"first" & return & "second"')
    end
  end

  describe '.configure_gemfile!' do
    around do |example|
      original = ENV.fetch('BUNDLE_GEMFILE', nil)
      example.run
    ensure
      if original.nil?
        ENV.delete('BUNDLE_GEMFILE')
      else
        ENV['BUNDLE_GEMFILE'] = original
      end
    end

    it 'points Bundler at the Lich Gemfile when launched from another directory' do
      Dir.mktmpdir('lich-gemcheck-home') do |dir|
        gemfile = File.join(dir, 'Gemfile')
        File.write(gemfile, "source 'https://rubygems.org'\n")
        stub_const('LICH_DIR', dir)
        ENV.delete('BUNDLE_GEMFILE')

        described_class.configure_gemfile!

        expect(ENV.fetch('BUNDLE_GEMFILE')).to eq(gemfile)
      end
    end

    it 'preserves an existing BUNDLE_GEMFILE override' do
      Dir.mktmpdir('lich-gemcheck-home') do |dir|
        File.write(File.join(dir, 'Gemfile'), "source 'https://rubygems.org'\n")
        stub_const('LICH_DIR', dir)
        ENV['BUNDLE_GEMFILE'] = '/custom/Gemfile'

        described_class.configure_gemfile!

        expect(ENV.fetch('BUNDLE_GEMFILE')).to eq('/custom/Gemfile')
      end
    end

    it 'leaves BUNDLE_GEMFILE unset when LICH_DIR is undefined' do
      hide_const('LICH_DIR')
      ENV.delete('BUNDLE_GEMFILE')

      described_class.configure_gemfile!

      expect(ENV['BUNDLE_GEMFILE']).to be_nil
    end

    it 'leaves BUNDLE_GEMFILE unset when the Lich Gemfile does not exist' do
      Dir.mktmpdir('lich-gemcheck-home') do |dir|
        stub_const('LICH_DIR', dir)
        ENV.delete('BUNDLE_GEMFILE')

        described_class.configure_gemfile!

        expect(ENV['BUNDLE_GEMFILE']).to be_nil
      end
    end
  end

  describe '.self_healing_supported?' do
    it 'follows RubyGems Windows platform detection without loading the os gem' do
      allow(Gem).to receive(:win_platform?).and_return(true)
      expect(described_class.self_healing_supported?).to be(true)

      allow(Gem).to receive(:win_platform?).and_return(false)
      expect(described_class.self_healing_supported?).to be(false)
    end
  end

  describe '.bundler_recovery_supported?' do
    before { allow(Lich::BundlerRecovery).to receive(:supported?).and_return(true) }

    it 'is limited to the default runtime group so GTK cannot enter this path' do
      expect(described_class.bundler_recovery_supported?([:default])).to be(true)
      expect(described_class.bundler_recovery_supported?([:default, :gtk])).to be(false)
      expect(described_class.bundler_recovery_supported?([:gtk])).to be(false)
    end
  end

  describe '.required_dependencies on Windows' do
    it 'reads runtime groups without evaluating Gemfile plugins or requiring a shipped lockfile' do
      allow(described_class).to receive(:self_healing_supported?).and_return(true)
      source = "plugin 'must-not-run'\ngem 'sqlite3'\ngroup :gtk do\n gem 'gtk3'\nend\n"
      allow(File).to receive(:binread).and_return(source)
      expect(bundler).not_to receive(:definition)
      expect(described_class.required_dependencies([:default]).map(&:name)).to eq(['sqlite3'])
      expect(described_class.required_dependencies(%i[default gtk]).map(&:name)).to eq(%w[sqlite3 gtk3])
    end
  end

  describe '.missing_gems' do
    let(:default_present) do
      double('dep', name: 'sqlite3', requirement: Gem::Requirement.default, groups: [:default])
    end
    let(:default_missing) do
      double('dep', name: 'ox', requirement: Gem::Requirement.default, groups: [:default])
    end
    let(:dev_missing) do
      double('dep', name: 'rspec', requirement: Gem::Requirement.default, groups: [:development])
    end
    let(:definition) do
      double('definition', current_dependencies: [default_present, default_missing, dev_missing])
    end

    before do
      allow(bundler).to receive(:definition).and_return(definition)
      allow(Gem::Specification).to receive(:find_all_by_name)
        .with('sqlite3', anything).and_return([double('spec')])
      allow(Gem::Specification).to receive(:find_all_by_name)
        .with('ox', anything).and_return([])
      allow(Gem::Specification).to receive(:find_all_by_name)
        .with('rspec', anything).and_return([])
    end

    it 'returns only missing gems in the requested groups' do
      expect(described_class.missing_gems([:default])).to eq(['ox'])
    end

    it 'includes gems from all requested groups' do
      expect(described_class.missing_gems([:default, :development])).to eq(%w[ox rspec])
    end

    it 'excludes gems from groups not requested' do
      expect(described_class.missing_gems([:default])).not_to include('rspec')
    end

    it 'defaults to :default when no groups are given' do
      expect(described_class.missing_gems).to eq(['ox'])
    end

    # Bundler 4.1 dependencies answer plugin?; the doubles above do not, as in
    # Bundler 4.0.
    context 'when Bundler lists Gemfile plugins as dependencies' do
      let(:listed) do
        { 'rubygems-requirements-system' => true, 'ox' => false }.map do |name, plugin|
          double(name, name: name, requirement: Gem::Requirement.default, groups: [:default], plugin?: plugin)
        end
      end

      before do
        allow(definition).to receive(:current_dependencies).and_return(listed)
        allow(Gem::Specification).to receive(:find_all_by_name).and_return([])
      end

      it 'reports a missing gem but never a plugin' do
        expect(described_class.missing_gems([:default])).to eq(['ox'])
      end

      it 'starts without a repair prompt when only a plugin is not installed' do
        allow(definition).to receive(:current_dependencies).and_return(listed.first(1))
        allow(described_class).to receive_messages(bypass_requested?: false, configure_gemfile!: nil, self_healing_supported?: false)
        expect(described_class).not_to receive(:recover_with_bundler_consent!)
        expect(described_class).not_to receive(:alert)

        expect(described_class.verify!(:default)).to be_nil
      end
    end

    it 'sorts and uniqs the result' do
      dup_missing = double('dep', name: 'ox', requirement: Gem::Requirement.default, groups: [:default])
      other_missing = double('dep', name: 'atk', requirement: Gem::Requirement.default, groups: [:default])
      allow(definition).to receive(:current_dependencies)
        .and_return([default_missing, dup_missing, other_missing])
      allow(Gem::Specification).to receive(:find_all_by_name)
        .with('atk', anything).and_return([])

      expect(described_class.missing_gems([:default])).to eq(%w[atk ox])
    end

    it 'surfaces declaration lookup failures instead of returning an empty missing list' do
      allow(bundler).to receive(:definition).and_raise(StandardError)
      expect { described_class.missing_gems([:default]) }.to raise_error(Lich::DependencyRecovery::Error, /could not read required gem declarations/)
    end
  end

  describe '.all_groups' do
    it 'returns the groups from Bundler.definition' do
      allow(bundler).to receive(:definition)
        .and_return(double('definition', groups: [:default, :development, :gtk]))
      expect(described_class.all_groups).to eq([:default, :development, :gtk])
    end

    it 'returns [:default] when Bundler.definition raises' do
      allow(bundler).to receive(:definition).and_raise(StandardError)
      expect(described_class.all_groups).to eq([:default])
    end
  end

  describe '.alert' do
    before { allow(described_class).to receive(:write_log) }

    it 'writes the log before dispatching' do
      stub_const('RUBY_PLATFORM', 'x86_64-linux')
      allow(described_class).to receive(:alert_linux)
      expect(described_class).to receive(:write_log).ordered
      expect(described_class).to receive(:alert_linux).ordered
      described_class.alert
    end

    {
      'x64-mingw-ucrt'  => :alert_windows,
      'i386-mswin32'    => :alert_windows,
      'x86_64-cygwin'   => :alert_windows,
      'x86_64-darwin23' => :alert_macos,
      'x86_64-linux'    => :alert_linux,
      'amd64-freebsd14' => :alert_linux
    }.each do |platform, handler|
      it "dispatches #{platform.inspect} to #{handler}" do
        stub_const('RUBY_PLATFORM', platform)
        expect(described_class).to receive(handler)
        described_class.alert
      end
    end

    it 'forwards the composed body to the platform handler' do
      stub_const('RUBY_PLATFORM', 'x86_64-linux')
      expect(described_class).to receive(:alert_linux) do |body|
        expect(body).to include('- ox')
      end
      described_class.alert(missing: ['ox'])
    end
  end

  describe '.message' do
    it 'returns the Windows message on mingw' do
      stub_const('RUBY_PLATFORM', 'x64-mingw-ucrt')
      expect(described_class.message).to eq(described_class::WINDOWS_MESSAGE)
    end

    it 'returns the Windows message on mswin' do
      stub_const('RUBY_PLATFORM', 'i386-mswin32')
      expect(described_class.message).to eq(described_class::WINDOWS_MESSAGE)
    end

    it 'returns the Unix message on darwin' do
      stub_const('RUBY_PLATFORM', 'x86_64-darwin23')
      expect(described_class.message).to eq(described_class::UNIX_MESSAGE)
    end

    it 'returns the Unix message on linux' do
      stub_const('RUBY_PLATFORM', 'x86_64-linux')
      expect(described_class.message).to eq(described_class::UNIX_MESSAGE)
    end
  end

  describe '.build_alert_body' do
    before { stub_const('RUBY_PLATFORM', 'x86_64-linux') }

    it 'includes only the platform message when nothing else is given' do
      body = described_class.build_alert_body([], nil)
      expect(body).to include(described_class::UNIX_MESSAGE)
      expect(body).not_to include('Missing gems:')
      expect(body).not_to include('Underlying error:')
    end

    it 'appends a bulleted list when gems are provided' do
      body = described_class.build_alert_body(%w[ox sqlite3], nil)
      expect(body).to include('Missing gems:')
      expect(body).to include('- ox')
      expect(body).to include('- sqlite3')
    end

    it 'shows the underlying error when no gems were detected' do
      error = double('error', message: "Could not find gem 'transitive' in locally installed gems.")
      body = described_class.build_alert_body([], error)
      expect(body).to include('Underlying error:')
      expect(body).to include("Could not find gem 'transitive'")
    end

    it 'shows both the detected list and the underlying error when both are present' do
      error = double('error', message: 'cannot load such file -- glib2.so')
      body = described_class.build_alert_body(['gtk3'], error)
      expect(body).to include('Missing gems:')
      expect(body).to include('Underlying error:')
      expect(body).to include('cannot load such file -- glib2.so')
    end

    it 'points at the log file when TEMP_DIR is defined' do
      body = described_class.build_alert_body([], nil)
      expect(body).to include(described_class::LOG_FILENAME)
    end
  end

  describe '.write_log' do
    let(:log_path) { File.join(TEMP_DIR, described_class::LOG_FILENAME) }

    before do
      FileUtils.rm_f(log_path)
      described_class.startup_notes.clear
    end
    after { FileUtils.rm_f(log_path) }

    it 'writes queued startup notes into one entry, in order, and clears them' do
      described_class.note("info: first\n  detail")
      described_class.note('info: second')
      described_class.write_log
      described_class.write_log
      contents = File.read(log_path)
      expect(contents).to include("  Noted earlier in this start:\n    info: first\n      detail\n    info: second\n")
      expect(contents.scan('Noted earlier in this start').length).to eq(1)
      expect(described_class.startup_notes).to eq([])
    end

    it 'marks a gem below its RubyInstaller floor in the dependency table when the floor error stops startup' do
      installed = Gem::Specification.find_all_by_name('json').map(&:version)
      allow(described_class).to receive(:required_dependencies).with([:default]).and_return([Gem::Dependency.new('json')])
      %i[alert_windows alert_macos alert_linux].each { |name| allow(described_class).to receive(name) }
      gems = [{ name: 'json', floor: Gem::Version.new('999.0'), installed: installed, active: nil, requirement: Gem::Requirement.default }]
      described_class.alert(error: Lich::AcceptedGemPolicy::RubyInventoryFloorError.new(gems, '4.0.9'))
      row = File.read(log_path).lines.find { |line| line.match?(/^\s+json\s/) }
      expect(row).to include("BELOW FLOOR 999.0 (#{installed.join(', ')})")
      expect(row).not_to include('OK (')
      expect(File.read(log_path)).to include('Underlying error:', 'which currently ships Ruby 4.0.9')
    end

    it 'writes the platform message to TEMP_DIR' do
      described_class.write_log
      expect(File.read(log_path)).to include("You're missing required Ruby gems")
    end

    it 'writes missing gem names when provided' do
      allow(described_class).to receive(:installed_versions).and_return([])
      described_class.write_log(missing: %w[ox sqlite3])
      contents = File.read(log_path)
      expect(contents).to include('Missing gems (detected):')
      expect(contents).to include('- ox')
      expect(contents).to include('- sqlite3')
    end

    it 'lists installed gems that only need a version repair apart from missing ones' do
      allow(described_class).to receive(:installed_versions).and_call_original
      allow(described_class).to receive(:installed_versions).with('ox').and_return([Gem::Version.new('2.14.28')])
      allow(described_class).to receive(:installed_versions).with('sqlite3').and_return([])
      described_class.write_log(missing: %w[ox sqlite3], error: described_class::ConsentError.new('user consent timed out'), version_repairs: %w[ox])
      contents = File.read(log_path)
      expect(contents).to include("Missing gems (detected):\n    - sqlite3\n")
      expect(contents).to include("Installed gems needing a version repair:\n    - ox (installed: 2.14.28)\n")
      expect(contents).to include('No gem repair ran: user consent timed out.')
      expect(contents).not_to include("You're missing required Ruby gems")
    end

    # The macOS/Linux load-failure alerts in init.rb pass an installed gem as
    # missing; the log and table must stay as they were (OK, no repair section).
    it 'keeps an installed gem under Missing and OK in the table unless a version repair was named' do
      allow(described_class).to receive(:installed_versions).and_return([Gem::Version.new('2.10.2')])
      allow(described_class).to receive(:dependency_report).and_call_original
      %i[alert_windows alert_macos alert_linux].each { |name| allow(described_class).to receive(name) }
      described_class.alert(missing: %w[sqlite3], groups: [:default], error: LoadError.new('sqlite3_native.so: cannot open'))
      contents = File.read(log_path)
      expect(contents).to include("Missing gems (detected):\n    - sqlite3\n")
      expect(contents).not_to include('needing a version repair', 'NEEDS VERSION REPAIR')
      expect(described_class).to have_received(:dependency_report).with([:default], floors: [], repairs: [])
    end

    it 'notes when the detector identified nothing' do
      described_class.write_log
      expect(File.read(log_path)).to include('none identified by GemCheck')
    end

    it 'writes the Bundler error details when provided' do
      error = double('error',
                     class: StandardError,
                     message: "Could not find gem 'foo' in locally installed gems.")
      described_class.write_log(error: error)
      contents = File.read(log_path)
      expect(contents).to include('Underlying error:')
      expect(contents).to include("Could not find gem 'foo'")
    end

    it 'includes diagnostic information' do
      described_class.write_log(groups: [:default, :gtk])
      contents = File.read(log_path)
      expect(contents).to include('Ruby:')
      expect(contents).to include('Bundler:')
      expect(contents).to include('Groups checked:  [:default, :gtk]')
      expect(contents).to include('Working dir:')
    end

    it 'records the Lich version, Ruby path and gem home' do
      stub_const('LICH_VERSION', '5.99.0')
      described_class.write_log
      contents = File.read(log_path)
      expect(contents).to include('Lich:            5.99.0')
      expect(contents).to include("Ruby path:       #{RbConfig.ruby}")
      expect(contents).to include("Gem home:        #{Gem.dir}")
      expect(contents).to include("Working dir:     #{Dir.pwd}")
    end

    it 'keeps only the newest whole entries once the log passes its size cap' do
      stub_const("#{described_class}::LOG_MAX_BYTES", 2_000)
      stub_const("#{described_class}::LOG_KEEP_BYTES", 1_000)
      File.open(log_path, 'w') { |f| 80.times { |i| f.puts "[old #{i}] Lich5 GemCheck failure", '  filler line', '' } }
      described_class.write_log(missing: ['newest'])
      contents = File.read(log_path)
      expect(contents).to start_with('[')
      expect(contents).not_to include('[old 0]')
      expect(contents).to include('[old 79]', '- newest')
      expect(contents.bytesize).to be < 1_000 + 4_000
    end

    it 'keeps an entry that starts exactly at the first byte of the kept window' do
      stub_const("#{described_class}::LOG_MAX_BYTES", 2_000)
      stub_const("#{described_class}::LOG_KEEP_BYTES", 1_000)
      header = "[kept] Lich5 GemCheck failure\n"
      kept = "#{header}#{'k' * (1_000 - header.bytesize - 1)}\n"
      expect(kept.bytesize).to eq(1_000)
      File.binwrite(log_path, "[old] Lich5 GemCheck failure\n#{'o' * 2_500}\n#{kept}")
      described_class.trim_log(log_path)
      expect(File.binread(log_path)).to eq(kept)
    end

    it 'writes queued notes and the ending exception for a start that stopped before init.rb flushed them' do
      described_class.note('info: queued')
      described_class.write_unflushed_notes(error: LoadError.new('cannot load such file -- ox'))
      contents = File.read(log_path)
      expect(contents).to include('Lich5 GemCheck start stopped before the Lich log opened', '    info: queued', 'Class:   LoadError')
      expect(contents).not_to include("You're missing required Ruby gems")
      expect(described_class.startup_notes).to eq([])
    end

    it 'writes nothing for an empty queue, and no error entry for a plain exit' do
      described_class.write_unflushed_notes(error: RuntimeError.new('ignored'))
      expect(File.exist?(log_path)).to be(false)
      described_class.note('info: queued')
      described_class.write_unflushed_notes(error: SystemExit.new(0))
      expect(File.read(log_path)).not_to include('Underlying error')
    end

    it 'includes the release URL on Windows' do
      stub_const('RUBY_PLATFORM', 'x64-mingw-ucrt')
      described_class.write_log
      expect(File.read(log_path)).to include(described_class::RELEASE_URL)
    end

    it 'omits the release URL on Unix platforms' do
      stub_const('RUBY_PLATFORM', 'x86_64-linux')
      described_class.write_log
      expect(File.read(log_path)).not_to include(described_class::RELEASE_URL)
    end

    it 'includes an ISO-style timestamp' do
      described_class.write_log
      expect(File.read(log_path)).to match(/\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}/)
    end

    it 'appends across multiple calls rather than overwriting' do
      2.times { described_class.write_log }
      expect(File.read(log_path).scan('Lich5 GemCheck failure').size).to eq(2)
    end

    it 'records approved recovery units without labelling the entry a failure' do
      units = [{ 'id' => 'gtk3-runtime', 'members' => %w[glib2 gtk3] }]
      described_class.write_recovery_log(missing: ['gtk3'], groups: [:gtk], units: units)

      contents = File.read(log_path)
      expect(contents).to include('Lich5 GemCheck recovery')
      expect(contents).to include('Approved manifest recovery units:')
      expect(contents).to include('GTK3 runtime bundle: glib2, gtk3')
      expect(contents).not_to include('Lich5 GemCheck failure')
    end

    it 'swallows filesystem errors silently' do
      allow(File).to receive(:open).and_raise(Errno::EACCES)
      expect { described_class.write_log }.not_to raise_error
    end
  end

  describe '.dependency_report with RubyInstaller floors' do
    it 'marks a gem below its floor instead of printing OK' do
      dep = double('dep', name: 'openssl', requirement: Gem::Requirement.default, groups: [:default])
      allow(described_class).to receive(:required_dependencies).and_return([dep])
      allow(Gem::Specification).to receive(:find_all_by_name).with('openssl', dep.requirement).and_return([double(version: Gem::Version.new('4.0.0'))])
      floors = [{ name: 'openssl', floor: Gem::Version.new('4.0.2') }]
      expect(described_class.dependency_report([:default])).to include('OK (4.0.0)')
      report = described_class.dependency_report([:default], floors: floors)
      expect(report).to include('BELOW FLOOR 4.0.2 (4.0.0)')
      expect(report).not_to include('OK')
    end
  end

  describe '.dependency_report' do
    let(:present_dep) do
      double('dep', name: 'ox', requirement: Gem::Requirement.default, groups: [:default])
    end
    let(:missing_dep) do
      double('dep', name: 'atk', requirement: Gem::Requirement.default, groups: [:default])
    end
    let(:out_of_scope_dep) do
      double('dep', name: 'rspec', requirement: Gem::Requirement.default, groups: [:development])
    end

    before do
      allow(bundler).to receive(:definition).and_return(
        double('definition', current_dependencies: [present_dep, missing_dep, out_of_scope_dep])
      )
      allow(Gem::Specification).to receive(:find_all_by_name)
        .with('ox', anything).and_return([double('spec', version: Gem::Version.new('2.14.28'))])
      allow(Gem::Specification).to receive(:find_all_by_name)
        .with('atk', anything).and_return([])
    end

    it 'reports OK with version for installed gems in scope' do
      expect(described_class.dependency_report([:default])).to include('ox').and include('OK')
    end

    it 'does not call an installed gem OK when this start must repair its version' do
      row = described_class.dependency_report([:default], repairs: %w[ox atk]).lines.find { |line| line.start_with?('ox') }
      expect(row).to include('NEEDS VERSION REPAIR (2.14.28 installed)')
      expect(row).not_to include('OK')
      expect(described_class.dependency_report([:default], repairs: %w[atk])).to include('MISSING')
    end

    it 'reports MISSING for uninstalled gems in scope' do
      expect(described_class.dependency_report([:default])).to include('atk').and include('MISSING')
    end

    it 'excludes gems from non-requested groups' do
      expect(described_class.dependency_report([:default])).not_to include('rspec')
    end

    it 'returns (none) when no dependencies match the requested groups' do
      expect(described_class.dependency_report([:nonexistent])).to eq('(none)')
    end
  end

  describe '.alert_linux' do
    def stub_only_available(tool)
      allow(described_class).to receive(:cmd_available?).and_return(false)
      allow(described_class).to receive(:cmd_available?).with(tool).and_return(true)
    end

    # The dialog chain is only reached with no terminal attached. Stub both
    # streams explicitly rather than inheriting whatever the runner happens to
    # have -- rspec's stdout is a tty when run directly in a terminal and a
    # pipe under CI, which would otherwise make these pass or fail by accident.
    before do
      allow($stdout).to receive(:isatty).and_return(false)
      allow($stderr).to receive(:isatty).and_return(false)
      allow(described_class).to receive(:warn)
    end

    it 'always warns, whether or not a dialog follows' do
      stub_only_available('zenity')
      allow(described_class).to receive(:run_with_timeout)

      expect(described_class).to receive(:warn).with(/!!ALERT!!.*body text/m).twice

      described_class.alert_linux('body text')             # no tty: warn + dialog
      allow($stdout).to receive(:isatty).and_return(true)
      described_class.alert_linux('body text')             # tty: warn only
    end

    context 'when a terminal is attached' do
      it 'does not wait on a dialog, even when zenity is available' do
        stub_only_available('zenity')
        allow($stdout).to receive(:isatty).and_return(true)

        expect(described_class).not_to receive(:run_with_timeout)
        expect(described_class).to receive(:warn).with(/!!ALERT!!.*body text/m)

        described_class.alert_linux('body text')
      end

      it 'treats a terminal on stderr alone as interactive' do
        stub_only_available('zenity')
        allow($stderr).to receive(:isatty).and_return(true)

        expect(described_class).not_to receive(:run_with_timeout)

        described_class.alert_linux('body text')
      end
    end

    context 'when no dialog tool is available and no terminal is attached' do
      it 'still reports on stderr' do
        allow(described_class).to receive(:cmd_available?).and_return(false)

        expect(described_class).to receive(:warn).with(/!!ALERT!!.*body text/m)

        described_class.alert_linux('body text')
      end
    end

    context 'when zenity is available' do
      before { stub_only_available('zenity') }

      it 'shows a zenity info dialog bounded by a timeout' do
        expect(described_class).to receive(:run_with_timeout)
          .with(['zenity', '--info', '--title', described_class::TITLE, '--text', 'body text'],
                described_class::ALERT_TIMEOUT_SECONDS)
        described_class.alert_linux('body text')
      end
    end

    context 'when only kdialog is available' do
      before { stub_only_available('kdialog') }

      it 'shows a kdialog msgbox bounded by a timeout' do
        expect(described_class).to receive(:run_with_timeout)
          .with(['kdialog', '--title', described_class::TITLE, '--msgbox', 'body text'],
                described_class::ALERT_TIMEOUT_SECONDS)
        described_class.alert_linux('body text')
      end
    end

    context 'when only xmessage is available' do
      before { stub_only_available('xmessage') }

      it 'shows an xmessage dialog bounded by a timeout' do
        expect(described_class).to receive(:run_with_timeout)
          .with(['xmessage', '-center', 'body text'], described_class::ALERT_TIMEOUT_SECONDS)
        described_class.alert_linux('body text')
      end
    end
  end

  # Lich.msgbox routes non-Windows startup errors here with its own title
  # (1853:RC4@S7). Every dialog tool is a stub: no real dialog is shown.
  describe '.show_notice titles' do
    it 'defaults to the missing-gems title and dispatches by platform' do
      stub_const('RUBY_PLATFORM', 'x86_64-darwin23')
      expect(described_class).to receive(:alert_macos).with('body', title: described_class::TITLE)
      described_class.show_notice('body')
    end

    it 'passes a caller title to the macOS dialog script' do
      stub_const('RUBY_PLATFORM', 'x86_64-darwin23')
      io = StringIO.new
      allow(io).to receive(:close_write)
      allow(IO).to receive(:popen).with(['osascript', '-'], 'r+').and_yield(io)

      described_class.show_notice('body', title: 'Lich v1')

      expect(io.string).to include('with title "Lich v1"')
      expect(io.string).not_to include(described_class::TITLE)
    end

    it 'passes a caller title to the Linux dialog tool when no terminal is attached' do
      stub_const('RUBY_PLATFORM', 'x86_64-linux')
      allow($stdout).to receive(:isatty).and_return(false)
      allow($stderr).to receive(:isatty).and_return(false)
      allow(described_class).to receive(:warn)
      allow(described_class).to receive(:cmd_available?).and_return(false)
      allow(described_class).to receive(:cmd_available?).with('zenity').and_return(true)

      expect(described_class).to receive(:run_with_timeout)
        .with(['zenity', '--info', '--title', 'Lich v1', '--text', 'body'], described_class::ALERT_TIMEOUT_SECONDS)
      described_class.show_notice('body', title: 'Lich v1')
    end

    it 'passes a caller title to the Windows notice' do
      shell = double('WScript.Shell')
      stub_const('WIN32OLE', Class.new)
      allow(described_class).to receive(:require).with('win32ole').and_return(true)
      allow(WIN32OLE).to receive(:new).with('WScript.Shell').and_return(shell)
      expect(shell).to receive(:Popup).with('body', described_class::CONSENT_TIMEOUT_SECONDS, 'Lich v1', 64)

      described_class.notice_windows('body', title: 'Lich v1')
    end
  end

  describe '.cmd_available?' do
    it 'returns true when `which` exits successfully' do
      allow(described_class).to receive(:system)
        .with('which', 'ls', out: File::NULL, err: File::NULL).and_return(true)
      expect(described_class.cmd_available?('ls')).to be(true)
    end

    it 'returns false when `which` fails' do
      allow(described_class).to receive(:system)
        .with('which', 'definitely-not-a-real-command', out: File::NULL, err: File::NULL)
        .and_return(false)
      expect(described_class.cmd_available?('definitely-not-a-real-command')).to be(false)
    end
  end

  describe '.run_with_timeout' do
    it 'returns true when the command exits on its own before the timeout' do
      expect(described_class.run_with_timeout(['true'], 5)).to be(true)
    end

    it 'kills the process and returns false when it outlives the timeout' do
      elapsed = Benchmark.realtime do
        expect(described_class.run_with_timeout(['sleep', '30'], 1)).to be(false)
      end
      expect(elapsed).to be < 5
    end

    it 'leaves no child behind once it has timed out' do
      pid = nil
      allow(Process).to(receive(:spawn).and_wrap_original { |m, *args, **kw| pid = m.call(*args, **kw) })
      expect(described_class.run_with_timeout(['sleep', '30'], 1)).to be(false)
      expect { Process.kill(0, pid) }.to raise_error(Errno::ESRCH)
    end

    it 'ends the child with KILL on Windows, where TERM raises Errno::EINVAL' do
      allow(Gem).to receive(:win_platform?).and_return(true)
      expect(Process).to receive(:kill).with('KILL', kind_of(Integer)).and_call_original
      expect(described_class.run_with_timeout(['sleep', '30'], 1)).to be(false)
    end

    it 'ends the child with TERM off Windows' do
      skip 'Windows Ruby cannot deliver TERM to a real child' if Gem.win_platform?
      allow(Gem).to receive(:win_platform?).and_return(false)
      expect(Process).to receive(:kill).with('TERM', kind_of(Integer)).and_call_original
      expect(described_class.run_with_timeout(['sleep', '30'], 1)).to be(false)
    end

    it 'does not signal a child that exits before the timeout' do
      expect(Process).not_to receive(:kill)
      expect(described_class.run_with_timeout(['true'], 5)).to be(true)
    end
  end

  describe 'policy diagnostics and native repair guidance' do
    before do
      stub_const('RUBY_PLATFORM', 'x64-mingw-ucrt')
      allow(described_class).to receive(:write_log)
    end

    it 'stops an offline installation that needs a repair with retry guidance and no installer link' do
      error = Lich::AcceptedGemPolicy::AcquisitionError.new('SocketError: offline')
      body = described_class.build_alert_body([], error)
      expect(body).to include('Check your network connection and retry', 'need a repair that requires it')
      expect(body).not_to include("You're missing", 'Missing gems:')
      expect(described_class).to receive(:alert_windows).with(body, download: false)
      described_class.alert(error: error)
    end

    it 'gives a staging timeout retry guidance without an installer link' do
      error = Lich::DependencyRecovery::StagingTimeoutError.new('staging timed out')
      body = described_class.build_alert_body([], error)
      expect(body).to include('download timed out', 'Check your connection and retry')
      expect(body).not_to include('reinstall', "You're missing")
      expect(described_class).to receive(:alert_windows).with(body, download: false)
      described_class.alert(error: error)
    end

    it 'names the unwritable gem folder fix without offering an installer' do
      error = Lich::DependencyRecovery::GemHomeNotWritableError.new(
        'C:\\Ruby4Lich5\\4.0.9\\lib\\ruby\\gems\\4.0.0\\plugins is marked read-only, so gems cannot be installed. ' \
        'Open a Command Prompt and run: attrib -R "C:\\Ruby4Lich5\\4.0.9\\lib\\ruby\\gems\\4.0.0\\plugins"'
      )
      body = described_class.build_alert_body(['sqlite3'], error)
      expect(body).to start_with('Lich cannot write to its Ruby gem folder')
      expect(body).to include('attrib -R "C:\\Ruby4Lich5\\4.0.9\\lib\\ruby\\gems\\4.0.0\\plugins"')
      expect(body).not_to include("You're missing", 'reinstall')
      expect(described_class).to receive(:alert_windows).with(body, download: false)
      described_class.alert(error: error, missing: ['sqlite3'])
    end

    it 'explains missing server coverage without offering an installer' do
      error = Lich::AcceptedGemPolicy::CoverageError.new('missing root')
      body = described_class.build_alert_body([], error)
      expect(body).to include('release maintainer', 'reinstalling Ruby will not fix')
      expect(described_class).to receive(:alert_windows).with(body, download: false)
      described_class.alert(error: error)
    end

    it 'explains an unsupported runtime with manual install guidance and the installer link' do
      error = Lich::AcceptedGemPolicy::UnsupportedRuntimeError.new('manifest has no target for Ruby 4.0 on aarch64-mingw-ucrt')
      body = described_class.build_alert_body(['ox'], error)
      expect(body).to start_with("Automatic gem repair is not available for Ruby #{RUBY_VERSION} on #{Gem::Platform.local}.")
      expect(body).to include('gem install', 'Ruby4Lich5 installer (on ARM64, Windows 11 only)', 'Missing gems:', 'no target')
      expect(body).not_to include('release maintainer')
      expect(described_class).to receive(:alert_windows).with(body, download: true)
      described_class.alert(error: error, missing: ['ox'])
    end

    it 'explains malformed policy separately from missing installed gems' do
      body = described_class.build_alert_body([], Lich::AcceptedGemPolicy::InvalidPolicyError.new('schema'))
      expect(body).to include('invalid or incompatible', 'published policy')
      expect(body).not_to include("You're missing")
    end

    it 'offers repair guidance and the installer link for a damaged local dependency' do
      error = Lich::AcceptedGemPolicy::LocalInstallationError.new('local-child is missing')
      body = described_class.build_alert_body([], error)
      expect(body).to include('missing gem dependency', 'Repair or reinstall Ruby4Lich5', 'local-child is missing')
      expect(body).not_to include('release maintainer', 'could not retrieve')
      expect(described_class).to receive(:alert_windows).with(body, download: true)
      described_class.alert(error: error)
    end

    it 'names each gem below its RubyInstaller floor and the Ruby to install' do
      gems = [{ name: 'openssl', floor: Gem::Version.new('4.0.2'), installed: [Gem::Version.new('4.0.0')], active: nil, requirement: Gem::Requirement.default }]
      error = Lich::AcceptedGemPolicy::RubyInventoryFloorError.new(gems, '4.0.9', running_ruby: '4.0.5')
      body = described_class.build_alert_body([], error)
      expect(body).to include('- openssl 4.0.0 (needs 4.0.2 or newer)', 'Install Ruby4Lich5, which currently ships Ruby 4.0.9, then start Lich again', 'cannot update these gems itself')
      expect(body).not_to include("You're missing", 'repair the Ruby installation', 'Underlying error')
      expect(body.scan('which currently ships Ruby 4.0.9').length).to eq(1)
      expect(described_class).to receive(:alert_windows).with(body, download: true)
      described_class.alert(error: error)
    end

    it 'does not open a browser when a policy-only Windows notice is acknowledged' do
      allow(described_class).to receive(:require).with('win32ole').and_return(true)
      shell = double('shell')
      stub_const('WIN32OLE', Class.new)
      allow(WIN32OLE).to receive(:new).with('WScript.Shell').and_return(shell)
      expect(shell).to receive(:Popup).with('retry', described_class::ALERT_TIMEOUT_SECONDS, described_class::TITLE, 64).and_return(1)
      expect(shell).not_to receive(:Run)
      described_class.alert_windows('retry', download: false)
    end

    it 'tells the user to close other instances before consenting to native repair' do
      prompt = described_class.build_recovery_prompt([{ 'id' => 'sqlite3', 'members' => ['sqlite3'] }])
      expect(prompt).to include('Close all other Lich instances', 'native DLLs', 'restarts Lich')
      expect(prompt.index('Close all other Lich instances')).to be < prompt.index('Install now?')
    end

    it 'retains fail-closed non-Windows startup for a missing Gemfile without fetching policy' do
      allow(described_class).to receive(:self_healing_supported?).and_return(false)
      allow(described_class).to receive(:configure_gemfile!)
      allow(bundler).to receive(:definition).and_raise(Errno::ENOENT, 'Gemfile')
      expect(Lich::DependencyRecovery).not_to receive(:new)
      expect(described_class).to receive(:alert) do |missing:, groups:, error:|
        expect(missing).to be_empty
        expect(groups).to eq([:default])
        expect(error).to be_a(described_class::DeclarationError)
        expect(described_class.build_alert_body(missing, error)).to include('Restore the Gemfile')
      end
      expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
    end
  end

  it 'logs policy failures without a misleading download link or loading Bundler on Windows' do
    stub_const('RUBY_PLATFORM', 'x64-mingw-ucrt')
    allow(described_class).to receive(:self_healing_supported?).and_return(true)
    allow(described_class).to receive(:required_dependencies).and_return([])
    expect(described_class).not_to receive(:bundler)
    described_class.write_log(error: Lich::AcceptedGemPolicy::AcquisitionError.new('offline'))
    contents = File.read(File.join(TEMP_DIR, described_class::LOG_FILENAME))
    latest = contents.split('Lich5 GemCheck failure').last
    expect(latest).to include('Check your network connection', 'Underlying error:')
    expect(latest).not_to include('Download:', "You're missing")
  end

  describe 'policy diagnostics and native repair guidance' do
    before do
      stub_const('RUBY_PLATFORM', 'x64-mingw-ucrt')
      allow(described_class).to receive(:write_log)
    end

    it 'stops an offline installation that needs a repair with retry guidance and no installer link' do
      error = Lich::AcceptedGemPolicy::AcquisitionError.new('SocketError: offline')
      body = described_class.build_alert_body([], error)
      expect(body).to include('Check your network connection and retry', 'need a repair that requires it')
      expect(body).not_to include("You're missing", 'Missing gems:')
      expect(described_class).to receive(:alert_windows).with(body, download: false)
      described_class.alert(error: error)
    end

    it 'gives a staging timeout retry guidance without an installer link' do
      error = Lich::DependencyRecovery::StagingTimeoutError.new('staging timed out')
      body = described_class.build_alert_body([], error)
      expect(body).to include('download timed out', 'Check your connection and retry')
      expect(body).not_to include('reinstall', "You're missing")
      expect(described_class).to receive(:alert_windows).with(body, download: false)
      described_class.alert(error: error)
    end

    it 'explains missing server coverage without offering an installer' do
      error = Lich::AcceptedGemPolicy::CoverageError.new('missing root')
      body = described_class.build_alert_body([], error)
      expect(body).to include('release maintainer', 'reinstalling Ruby will not fix')
      expect(described_class).to receive(:alert_windows).with(body, download: false)
      described_class.alert(error: error)
    end

    it 'explains malformed policy separately from missing installed gems' do
      body = described_class.build_alert_body([], Lich::AcceptedGemPolicy::InvalidPolicyError.new('schema'))
      expect(body).to include('invalid or incompatible', 'published policy')
      expect(body).not_to include("You're missing")
    end

    it 'offers repair guidance and the installer link for a damaged local dependency' do
      error = Lich::AcceptedGemPolicy::LocalInstallationError.new('local-child is missing')
      body = described_class.build_alert_body([], error)
      expect(body).to include('missing gem dependency', 'Repair or reinstall Ruby4Lich5', 'local-child is missing')
      expect(body).not_to include('release maintainer', 'could not retrieve')
      expect(described_class).to receive(:alert_windows).with(body, download: true)
      described_class.alert(error: error)
    end

    it 'does not open a browser when a policy-only Windows notice is acknowledged' do
      allow(described_class).to receive(:require).with('win32ole').and_return(true)
      shell = double('shell')
      stub_const('WIN32OLE', Class.new)
      allow(WIN32OLE).to receive(:new).with('WScript.Shell').and_return(shell)
      expect(shell).to receive(:Popup).with('retry', described_class::ALERT_TIMEOUT_SECONDS, described_class::TITLE, 64).and_return(1)
      expect(shell).not_to receive(:Run)
      described_class.alert_windows('retry', download: false)
    end

    it 'tells the user to close other instances before consenting to native repair' do
      prompt = described_class.build_recovery_prompt([{ 'id' => 'sqlite3', 'members' => ['sqlite3'] }])
      expect(prompt).to include('Close all other Lich instances', 'native DLLs', 'restarts Lich')
      expect(prompt.index('Close all other Lich instances')).to be < prompt.index('Install now?')
    end

    it 'retains fail-closed non-Windows startup for a missing Gemfile without fetching policy' do
      allow(described_class).to receive(:self_healing_supported?).and_return(false)
      allow(described_class).to receive(:configure_gemfile!)
      allow(bundler).to receive(:definition).and_raise(Errno::ENOENT, 'Gemfile')
      expect(Lich::DependencyRecovery).not_to receive(:new)
      expect(described_class).to receive(:alert) do |missing:, groups:, error:|
        expect(missing).to be_empty
        expect(groups).to eq([:default])
        expect(error).to be_a(described_class::DeclarationError)
        expect(described_class.build_alert_body(missing, error)).to include('Restore the Gemfile')
      end
      expect { described_class.verify! }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
    end
  end

  it 'logs policy failures without a misleading download link or loading Bundler on Windows' do
    stub_const('RUBY_PLATFORM', 'x64-mingw-ucrt')
    allow(described_class).to receive(:self_healing_supported?).and_return(true)
    allow(described_class).to receive(:required_dependencies).and_return([])
    expect(described_class).not_to receive(:bundler)
    described_class.write_log(error: Lich::AcceptedGemPolicy::AcquisitionError.new('offline'))
    contents = File.read(File.join(TEMP_DIR, described_class::LOG_FILENAME))
    latest = contents.split('Lich5 GemCheck failure').last
    expect(latest).to include('Check your network connection', 'Underlying error:')
    expect(latest).not_to include('Download:', "You're missing")
  end

  describe '.exit_after_scheduled_repair!' do
    def exit_status_and_output(argv)
      stub_const('ARGV', argv)
      status = nil
      output = StringIO.new
      original_stdout = $stdout
      $stdout = output
      begin
        described_class.exit_after_scheduled_repair!
      rescue SystemExit => e
        status = e.status
      ensure
        $stdout = original_stdout
      end
      [status, output.string]
    end

    it 'exits 0 silently for a session, which the repair helper relaunches' do
      expect(exit_status_and_output(['--login', 'Doug'])).to eq([0, ''])
    end

    it 'exits 0 silently for a bare launch' do
      expect(exit_status_and_output([])).to eq([0, ''])
    end

    it 'exits 1 and asks for a rerun for each one-shot command' do
      %w[-aa -cap -cmp -rmp -cem --convert-entries --web-login-test --active-sessions --session-info=Doug].each do |flag|
        status, output = exit_status_and_output([flag, 'x'])
        expect(status).to eq(1), flag
        expect(output).to include('Your command did not run'), flag
      end
    end

    it 'names the Windows recovery log where macOS Bundler recovery is not supported' do
      allow(Lich::BundlerRecovery).to receive(:supported?).and_return(false)

      expect(exit_status_and_output(['-rmp']).last).to include(described_class::LOG_FILENAME)
    end

    it 'names the Bundler recovery log on macOS' do
      allow(Lich::BundlerRecovery).to receive(:supported?).and_return(true)

      expect(exit_status_and_output(['-rmp']).last).to include(Lich::BundlerRecovery::LOG_FILENAME)
    end
  end
end
