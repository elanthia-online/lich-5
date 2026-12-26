# frozen_string_literal: true

require_relative '../../spec_helper'
require 'tmpdir'
require 'webui'

RSpec.describe Lich::WebUI::BrowserLauncher do
  # An explicit browser path must be a real executable file or open refuses it.
  # File tests only (no POSIX mode assertions), so this holds on Windows as well.
  let(:browser_directory) { Dir.mktmpdir('webui-launcher-browser') }
  let(:browser) do
    File.join(browser_directory, 'browser.exe').tap do |path|
      File.write(path, '')
      File.chmod(0o755, path)
    end
  end
  let(:browser_bundle) { File.join(browser_directory, 'Fixture Browser.app') }
  let(:bundle_browser) { File.join(browser_bundle, 'Contents', 'MacOS', 'Fixture Browser') }

  context 'with an explicit macOS application bundle' do
    before do |example|
      skip 'macOS bundle executables: extensionless files are not executable on native Windows' if example.metadata[:macos_bundle_executable] && OS.windows?
      FileUtils.mkdir_p(File.dirname(bundle_browser))
      File.write(bundle_browser, '')
      File.chmod(0o755, bundle_browser)
      File.write(File.join(browser_bundle, 'Contents', 'Info.plist'), <<~XML)
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
          <key>CFBundleExecutable</key><string>Fixture Browser</string>
        </dict></plist>
      XML
    end

    %w[environment argument].each do |origin|
      it "launches the resolved bundle executable from the #{origin}", :macos_bundle_executable do
        options = origin == 'environment' ? { environment: { 'LICH_WEBUI_BROWSER' => browser_bundle } } : { browser_path: browser_bundle, environment: {} }
        calls = []

        expect(described_class.open('http://127.0.0.1/', platform: 'darwin', **options,
                                    spawn: ->(*argv, **_options) { calls << argv; 42 },
                                    waitpid: ->(*) {}, thread_factory: ->(&work) { work.call })).to be(true)

        expect(calls.first.first).to eq(bundle_browser)
        expect(calls.first).to include('--new-window')
      end

      %w[trailing-slash uppercase].each do |variant|
        it "launches a #{variant} bundle path from the #{origin}", :macos_bundle_executable do
          bundle = variant == 'uppercase' ? browser_bundle.sub(/\.app\z/, '.APP') : browser_bundle
          File.rename(browser_bundle, bundle) if variant == 'uppercase'
          path = variant == 'trailing-slash' ? "#{bundle}/" : bundle
          options = origin == 'environment' ? { environment: { 'LICH_WEBUI_BROWSER' => path } } : { browser_path: path, environment: {} }
          calls = []

          expect(described_class.open('http://127.0.0.1/', platform: 'darwin', **options,
                                      spawn: ->(*argv, **_options) { calls << argv; 42 },
                                      waitpid: ->(*) {}, thread_factory: ->(&work) { work.call })).to be(true)

          expect(calls.first.first).to eq(File.join(bundle, 'Contents', 'MacOS', 'Fixture Browser'))
        end
      end

      it "names an unresolved bundle from the #{origin} in the failure message" do
        File.delete(bundle_browser)
        options = origin == 'environment' ? { environment: { 'LICH_WEBUI_BROWSER' => browser_bundle } } : { browser_path: browser_bundle, environment: {} }
        failures = []
        spawned = []

        expect(described_class.open('http://127.0.0.1/', platform: 'darwin', **options,
                                    spawn: ->(*) { spawned << true }, on_failure: ->(message) { failures << message })).to be(false)

        detail = if origin == 'environment'
                   "LICH_WEBUI_BROWSER names '#{browser_bundle}', which has no executable; fix or unset LICH_WEBUI_BROWSER"
                 else
                   "the configured browser application '#{browser_bundle}' has no executable; set the Browser path in the launcher Settings or clear it"
                 end
        expect(failures).to eq(["unable to open WebUI window: #{detail}"])
        expect(spawned).to be_empty
        expect { described_class.command_for('http://127.0.0.1/', platform: 'darwin', **options) }
          .to raise_error(Lich::WebUI::Error, detail)
      end
    end

    it 'resolves a binary property list with the native property-list reader', :macos_bundle_executable do
      plist = File.join(browser_bundle, 'Contents', 'Info.plist')
      File.write(plist, '<plist><dict>')
      status = instance_double(Process::Status, success?: true)
      allow(Open3).to receive(:capture3).with('/usr/bin/plutil', '-extract', 'CFBundleExecutable', 'raw', '--', plist)
                                        .and_return(["Fixture Browser\n", '', status])

      expect(described_class.command_for('http://127.0.0.1/', platform: 'darwin', browser_path: browser_bundle, environment: {}).first)
        .to eq(bundle_browser)
    end

    %w[linux mingw].each do |platform|
      it "keeps explicit application bundle paths unchanged on #{platform}" do
        expect(described_class.command_for('http://127.0.0.1/', platform: platform, browser_path: browser_bundle, environment: {}).first)
          .to eq(browser_bundle)
      end
    end
  end

  after do
    described_class.native_unavailable = false
    FileUtils.remove_entry(browser_directory) if File.directory?(browser_directory)
  end

  %w[darwin mingw linux].each do |platform|
    it "keeps launch credentials off #{platform} process arguments" do
      allow(File).to receive(:executable?).and_return(true)
      url = 'http://127.0.0.1:1234/auth?token=synthetic-launch-secret&to=%2F'
      arguments = nil
      result = described_class.open(url, platform: platform, environment: {},
                                    browser_path: platform == 'darwin' ? nil : browser,
                                    spawn: ->(*argv, **_options) { arguments = argv; 42 },
                                    on_exit: proc {}, waitpid: ->(*) {}, thread_factory: ->(&work) { work.call })
      expect(result).to be(true)
      expect(arguments.join(' ')).not_to include('synthetic-launch-secret')
    end
  end

  it 'selects the native macOS helper through OS.mac? and monitors it without a Chrome profile' do
    allow(OS).to receive(:mac?).and_return(true)
    allow(File).to receive(:executable?).with(Lich::WebUI::NativeHost::EXECUTABLE).and_return(true)
    calls = []
    contents = []
    started = []
    exited = []
    result = described_class.open('http://127.0.0.1:1234/', geometry: { width: 500, height: 350 }, environment: {},
                                  spawn: ->(*argv, **_options) { calls << argv; contents << File.read(argv[1]); 42 },
                                  on_start: ->(pid) { started << pid }, on_exit: -> { exited << true },
                                  waitpid: ->(pid, _flags) { pid }, thread_factory: ->(&work) { work.call })
    expect(result).to be(true)
    expect(calls.first).to match([Lich::WebUI::NativeHost::EXECUTABLE, a_string_ending_with('/launch.url'), '{"width":500,"height":350}'])
    expect(contents).to eq(['http://127.0.0.1:1234/'])
    expect(File.exist?(File.dirname(calls.first[1]))).to be(false)
    expect(started).to eq([42])
    expect(exited).to eq([true])
  end

  it 'reports a missing native helper without silently opening Chrome' do
    allow(OS).to receive(:mac?).and_return(true)
    allow(File).to receive(:executable?).with(Lich::WebUI::NativeHost::EXECUTABLE).and_return(false)
    expect(described_class).not_to receive(:app_browser_path)
    expect { described_class.command_for('http://127.0.0.1:1234/', environment: {}) }.to raise_error(Lich::WebUI::Error, /helper is missing/)
  end

  it 'opens an isolated browser launch file when native hosting is unavailable for the session' do
    allow(OS).to receive(:mac?).and_return(true)
    allow(described_class).to receive(:app_browser_path).with(hash_including(platform: 'darwin')).and_return(browser)
    expect(Lich::WebUI::NativeHost).not_to receive(:command_for)
    described_class.native_unavailable = true
    arguments = nil
    launch_path = nil

    expect(described_class.open('http://127.0.0.1:1234/auth?token=fixture-token', platform: 'darwin', environment: {},
                                spawn: lambda { |*argv, **_options|
                                  arguments = argv
                                  launch_path = URI::DEFAULT_PARSER.unescape(URI(argv.last.delete_prefix('--app=')).path).sub(%r{\A/(?=[A-Za-z]:/)}, '')
                                  expect(File.read(launch_path)).to include('fixture-token')
                                  42
                                },
                                waitpid: ->(*) {}, thread_factory: ->(&work) { work.call })).to be(true)

    expect(arguments.first).to eq(browser)
    expect(arguments).to include(a_string_starting_with('--user-data-dir='))
    expect(arguments.join(' ')).not_to include('fixture-token')
    expect(launch_path).to end_with('/launch.html')
    expect(File.exist?(File.dirname(launch_path))).to be(false)
  end

  it 'uses ordinary platform discovery off macOS without needing the native helper' do
    allow(OS).to receive(:mac?).and_return(false)
    allow(OS).to receive(:windows?).and_return(false)
    allow(OS).to receive(:host_os).and_return('linux')
    allow(described_class).to receive(:app_browser_path).with(hash_including(platform: 'linux')).and_return('/usr/bin/google-chrome')
    expect(Lich::WebUI::NativeHost).not_to receive(:command_for)
    expect(described_class.command_for('http://127.0.0.1/', environment: {})).to eq(
      ['/usr/bin/google-chrome', '--new-window', '--app=http://127.0.0.1/']
    )
  end

  it 'keeps discovery examples independent of a LICH_WEBUI_BROWSER set in the process environment' do
    variable = Lich::WebUI::BrowserLauncher::ENVIRONMENT_VARIABLE
    saved = ENV.fetch(variable, nil)
    ENV[variable] = browser
    allow(OS).to receive(:mac?).and_return(false)
    allow(OS).to receive(:windows?).and_return(false)
    allow(OS).to receive(:host_os).and_return('linux')
    expect(described_class).to receive(:app_browser_path).with(hash_including(platform: 'linux'))
                                                         .and_return('/usr/bin/google-chrome')
    expect(described_class.command_for('http://127.0.0.1/', environment: {}).first).to eq('/usr/bin/google-chrome')
  ensure
    saved.nil? ? ENV.delete(variable) : ENV[variable] = saved
  end

  it 'isolates and reaps a browser even without an exit callback' do
    calls = []
    launch_file = nil
    spawn = lambda do |*arguments, **options|
      calls << [arguments, options]
      launch_file = URI::DEFAULT_PARSER.unescape(URI(arguments.last.delete_prefix('--app=')).path).sub(%r{\A/(?=[A-Za-z]:/)}, '')
      expect(File.read(launch_file)).to include('token=x&amp;to=%2F')
      unless OS.windows?
        expect(File.stat(launch_file).mode & 0o777).to eq(0o600)
        expect(File.stat(File.dirname(launch_file)).mode & 0o777).to eq(0o700)
      end
      42
    end
    waited = []

    expect(described_class.open('http://127.0.0.1:1234/auth?token=x&to=%2F', spawn: spawn,
                                waitpid: ->(pid, _flags) { waited << pid }, thread_factory: ->(&work) { work.call },
                                platform: 'darwin', browser_path: browser)).to be(true)
    expect(calls.first.first).to include(browser, '--new-window', a_string_starting_with('--user-data-dir='))
    expect(calls.first.last).to eq(out: File::NULL, err: File::NULL)
    expect(waited).to eq([42])
    expect(File.exist?(File.dirname(launch_file))).to be(false)
  end

  it 'owns and monitors an isolated app process when an exit callback is supplied' do
    calls = []
    waited = []
    started = []
    exited = []
    profile = nil
    spawn = lambda do |*arguments, **options|
      calls << [arguments, options]
      profile = arguments.find { |argument| argument.start_with?('--user-data-dir=') }.split('=', 2).last
      73
    end

    expect(described_class.open(
             'http://127.0.0.1:1234/', spawn: spawn,
             platform: 'darwin', browser_path: browser, on_exit: -> { exited << true },
             on_start: ->(pid) { started << pid }, waitpid: ->(pid, flags) { waited << [pid, flags]; pid },
             thread_factory: ->(&work) { work.call }
           )).to be(true)
    expect(calls.first.first).to include(
      "--user-data-dir=#{profile}", '--no-first-run', '--no-default-browser-check'
    )
    expect(started).to eq([73])
    expect(waited).to eq([[73, 0]])
    expect(exited).to eq([true])
    expect(File.exist?(profile)).to be(false)
  end

  it 'still reports exit and removes its profile when the child was already reaped' do
    exited = []
    profile = nil
    spawn = lambda do |*arguments, **_options|
      profile = arguments.find { |argument| argument.start_with?('--user-data-dir=') }.split('=', 2).last
      74
    end

    expect(described_class.open(
             'http://127.0.0.1:1234/', spawn: spawn, platform: 'darwin',
             browser_path: browser, on_exit: -> { exited << true },
             waitpid: ->(*) { raise Errno::ECHILD }, thread_factory: ->(&work) { work.call }
           )).to be(true)
    expect(exited).to eq([true])
    expect(File.exist?(profile)).to be(false)
  end

  it 'discovers Google Chrome without considering Chromium or a generic browser opener' do
    executable = lambda do |path|
      path == '/usr/bin/google-chrome-stable'
    end

    expect(described_class.google_chrome_path(platform: 'linux', executable: executable))
      .to eq('/usr/bin/google-chrome-stable')
    expect(described_class.chrome_candidates(platform: 'linux', environment: {}))
      .not_to include('/usr/bin/chromium', '/usr/bin/xdg-open')
  end

  it 'builds the conventional Windows Google Chrome candidates' do
    environment = {
      'PROGRAMFILES'      => 'C:/Program Files',
      'PROGRAMFILES(X86)' => 'C:/Program Files (x86)',
      'LOCALAPPDATA'      => 'C:/Users/example/AppData/Local',
    }

    expect(described_class.chrome_candidates(platform: 'mingw', environment: environment)).to eq([
                                                                                                   'C:/Program Files/Google/Chrome/Application/chrome.exe',
                                                                                                   'C:/Program Files (x86)/Google/Chrome/Application/chrome.exe',
                                                                                                   'C:/Users/example/AppData/Local/Google/Chrome/Application/chrome.exe',
                                                                                                 ])
  end

  it 'passes saved size and position to the app window without a shell' do
    command = described_class.command_for(
      'http://127.0.0.1/', platform: 'darwin', browser_path: '/Applications/Google Chrome',
      geometry: { width: 960, height: 720, position: [-120, 48] }
    )

    expect(command).to eq([
                            '/Applications/Google Chrome', '--new-window', '--window-size=960,720',
                            '--window-position=-120,48', '--app=http://127.0.0.1/'
                          ])
  end

  it 'keeps a self-placing page running only when a saved position may need correcting' do
    switch = '--disable-backgrounding-occluded-windows'
    command = lambda do |position, **options|
      described_class.command_for('http://127.0.0.1/', platform: 'mingw', browser_path: 'C:/chrome.exe', environment: {},
                                  geometry: { width: 960, height: 720, position: position }, **options)
    end

    expect(command.call([5000, 4000], self_placing: true).last(3))
      .to eq(['--window-position=5000,4000', switch, '--app=http://127.0.0.1/'])
    expect(command.call(nil, self_placing: true)).not_to include(switch)
    expect(command.call([5000, 4000])).not_to include(switch)
  end

  it 'passes a default size when no prior position exists' do
    expect(described_class.geometry_arguments(width: 840, height: 680, position: nil))
      .to eq(['--window-size=840,680'])
  end

  it 'prefers Google Chrome and falls back to Microsoft Edge on Windows' do
    environment = {
      'PROGRAMFILES'      => 'C:/Program Files',
      'PROGRAMFILES(X86)' => 'C:/Program Files (x86)',
      'LOCALAPPDATA'      => 'C:/Users/example/AppData/Local',
    }
    edge = 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe'

    expect(described_class.app_browser_path(platform: 'mingw', environment: environment,
                                            executable: ->(path) { path == edge })).to eq(edge)

    chrome = 'C:/Users/example/AppData/Local/Google/Chrome/Application/chrome.exe'
    available = [edge, chrome]
    expect(described_class.app_browser_path(platform: 'mingw', environment: environment,
                                            executable: ->(path) { available.include?(path) })).to eq(chrome)
  end

  it 'does not consider Microsoft Edge outside Windows' do
    expect(described_class.app_browser_path(platform: 'darwin', environment: {}, executable: ->(*) { false })).to be_nil
    expect(described_class.chrome_candidates(platform: 'darwin', environment: {})).not_to include(/Microsoft Edge/)
  end

  it 'prefers Chrome then discovers system or user Chromium installations on macOS' do
    chrome = described_class::MACOS_PATHS.first
    chromium = described_class::MACOS_CHROMIUM_PATHS.first
    available = [chromium, chrome]
    expect(described_class.app_browser_path(platform: 'darwin', environment: {},
                                            executable: ->(path) { available.include?(path) })).to eq(chrome)

    described_class::MACOS_CHROMIUM_PATHS.each do |candidate|
      expect(described_class.app_browser_path(platform: 'darwin', environment: {},
                                              executable: ->(path) { path == candidate })).to eq(candidate)
    end
  end

  it 'raises when Google Chrome is not installed' do
    allow(described_class).to receive(:app_browser_path).with(hash_including(platform: 'linux')).and_return(nil)

    expect do
      described_class.command_for('http://127.0.0.1/', platform: 'linux', environment: {})
    end.to raise_error(Lich::WebUI::Error, /Google Chrome or Chromium is required/)
  end

  it 'opens Windows app windows with Chrome or Edge and an isolated profile' do
    allow(described_class).to receive(:app_browser_path).with(hash_including(platform: 'mingw')).and_return('C:/Edge/msedge.exe')
    calls = []
    described_class.open('http://127.0.0.1/', platform: 'mingw', environment: {},
                         spawn: ->(*argv, **_options) { calls << argv; 42 }, on_exit: proc {},
                         waitpid: ->(*) {}, thread_factory: ->(&work) { work.call })
    expect(calls.first.first).to eq('C:/Edge/msedge.exe')
    expect(calls.first).to include(a_string_starting_with('--user-data-dir='))
    expect(calls.first.last).to start_with('--app=file:///')
  end

  it 'reports failure without exposing or executing the URL through a shell' do
    directory = nil
    messages = []
    allow(Lich).to receive(:log) { |message| messages << message }
    spawn = lambda do |*argv, **_options|
      directory = argv.find { |value| value.start_with?('--user-data-dir=') }.split('=', 2).last
      raise Errno::ENOENT, 'synthetic-private-error'
    end
    expect(described_class.open('http://127.0.0.1/', spawn: spawn, platform: 'darwin',
                                browser_path: browser)).to be(false)
    expect(File.exist?(directory)).to be(false)
    expect(messages.join).not_to include('synthetic-private-error')
  end

  it 'encodes special characters in the private bootstrap path' do
    Dir.mktmpdir('launch space-#-') do |directory|
      target = described_class.launch_file('http://127.0.0.1/', directory, native: nil)
      expect(URI(target).fragment).to be_nil
      path = URI::DEFAULT_PARSER.unescape(URI(target).path).sub(%r{\A/(?=[A-Za-z]:/)}, '')
      expect(File.read(path)).to include('url=http://127.0.0.1/')
    end
  end
end
