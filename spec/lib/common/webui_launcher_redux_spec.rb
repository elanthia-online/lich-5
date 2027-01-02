# frozen_string_literal: true

require_relative '../../spec_helper'
require_relative '../../login_spec_helper'
require 'common/webui_launcher'
require_relative '../../support/webui_launcher_fakes'

RSpec.describe Lich::Common::WebUILauncher do
  let(:entries) do
    [
      WebUISpecSupport::Launcher::Entry.new('entry-0', 'DOUG', 'Aldor', 'GS3', 'GemStone IV', 'stormfront', nil, nil, true, 1),
      WebUISpecSupport::Launcher::Entry.new('entry-1', 'DOUG', 'Bera', 'DR', 'DragonRealms', 'wizard', nil, nil, false, nil),
    ]
  end
  let(:catalog) { WebUISpecSupport::Launcher::ReduxCatalogFixture.new(entries: entries) }
  let(:launcher) do
    described_class.new(
      data_dir: '/fixture', catalog: catalog, on_launch: proc {}, browser_open: proc { true },
      frontend_locator: WebUISpecSupport::Launcher::ReduxFrontendLocator
    )
  end
  let(:tree) { launcher.send(:build_page).render.tree }

  def find(component, cid_suffix)
    component.each.find { |candidate| candidate.cid.end_with?(cid_suffix) }
  end

  it 'preserves the GTK top-level tab form, order, and saved-entry default' do
    tabs = find(tree, 'tabs:launcher-tabs')

    expect(tabs.type).to eq(:tabs)
    expect(tabs.props[:names]).to eq(['Saved Entry', 'Manual Entry', 'Account Management', 'Frontends'])
    expect(tabs.props[:selected]).to eq(0)
    expect(tabs.children.map(&:slot)).to eq(['Saved Entry', 'Manual Entry', 'Account Management', 'Frontends'])
  end

  it 'preserves favorites/account navigation and keeps row actions beside each saved row' do
    tabs = find(tree, 'tabs:saved-account-tabs')
    row = find(tree, 'group:entry-0')
    row_columns = row.children.first

    expect(tabs.props[:names]).to eq(['FAVORITES', 'DOUG'])
    expect(tabs.props[:vertical]).to be(true)
    expect(row_columns.type).to eq(:columns)
    expect(row_columns.props).to include(count: 3, weights: [7, 2, 1])
    expect(row_columns.children.map(&:type)).to eq([:button, :button, :button])
    expect(row_columns.children.map { |item| item.props[:label] })
      .to eq(['Aldor  |  GS Prime  |  Wrayth', 'Remove', 'filled_star'])
    expect(row.props[:presentation_role]).to eq('record')
    expect(row_columns.children.map { |item| item.props[:presentation_role] }).to eq(%w[record_primary record_secondary record_favorite])
    expect(row_columns.children.first.children.first.props[:fragments].map { |part| part[:content] }).to eq(['Aldor', 'GS Prime', 'Wrayth'])
    expect(row_columns.children.last.props[:checked]).to be(true)
    expect(row_columns.children.last.children.first.props[:content]).to eq([0x2605].pack('U'))
    expect(row_columns.children.first.props[:a11y_label]).to eq('Play Aldor')
    expect(row_columns.children.last.props[:a11y_label]).to eq('Unfavorite Aldor')
  end

  it 'keeps compact Play and Remove actions in list layout without exposing favorites' do
    list_launcher = described_class.new(
      data_dir: '/fixture', catalog: catalog, on_launch: proc {}, browser_open: proc { true }, tab_layout: false
    )
    rendered = list_launcher.send(:build_page).render.tree
    row = find(rendered, 'group:entry-1').children.first

    expect(row.props).to include(count: 2, weights: [8, 1])
    expect(row.children.map { |item| item.props[:label] }).to eq(['Play Bera | DR Prime | Wizard', 'Remove'])
    expect(row.children.first.props[:presentation_role]).to eq('record_primary')
    expect(row.children.first.children).to be_empty
    expect(rendered.each.none? { |component| component.cid.end_with?('button:favorite-entry-1') }).to be(true)
  end

  it 'puts the version in a bare page title rather than visible launcher content' do
    page = launcher.send(:build_page)

    expect(page.title).to match(/\ALich v/)
    expect(page.render.tree.props[:bare]).to be(true)
  end

  it 'uses the canonical compact realm names for every saved game instance' do
    realms = described_class::GAME_REALMS

    expect(realms).to eq(
      'GS3' => 'GS Prime', 'GSF' => 'GS Shattered', 'DRX' => 'DR Platinum', 'GST' => 'GS Test',
      'DR' => 'DR Prime', 'DRF' => 'DR Fallen', 'DRT' => 'DR Test'
    )
  end

  it 'labels every saved game instance as the GTK launcher does' do
    require 'common/gui/utilities'

    described_class::GAME_REALMS.each do |code, label|
      expect(Lich::Common::GUI::Utilities.game_code_to_realm(code)).to eq(label), code
    end
  end

  it 'labels a saved entry on a shut-down instance by its game code' do
    entry = Lich::Common::WebUILauncher::Catalog::Entry.new(
      'entry-0', 'DOUG', 'Platchar', 'GSX', 'GemStone IV Platinum', 'stormfront', nil, nil, false, nil
    )

    expect(launcher.send(:display_realm, entry)).to eq('GSX')
  end

  it 'authors saved geometry and persists bounded browser geometry proposals' do
    proposal = { width: 1000, height: 760, position: [-80, 60] }
    geometry_store = instance_double(
      Lich::Common::WebUILauncher::WindowGeometryStore,
      load: { width: 960, height: 720, position: [120, 48] }, validate: proposal
    )
    allow(geometry_store).to receive(:save).and_return(proposal)
    geometry_launcher = described_class.new(
      data_dir: '/fixture', catalog: catalog, on_launch: proc {}, browser_open: proc { true },
      geometry_store: geometry_store
    )
    page = geometry_launcher.send(:build_page)
    render = page.render
    geometry_control = find(render.tree, 'text_input:window-geometry')
    event = Struct.new(:payload).new({ value: '{"width":1000,"height":760,"position":[-80,60]}' })

    expect(render.facilities[:geometry]).to eq(width: 960, height: 720, x: 120, y: 48)
    expect(geometry_control.props[:hidden]).to be(true)
    expect(geometry_launcher.window_geometry_changed(event)).to eq(proposal)
    expect(geometry_store).to have_received(:validate).with(
      'width' => 1000, 'height' => 760, 'position' => [-80, 60]
    )
    # A resize updates memory only; the validated value is written once on close.
    expect(geometry_store).not_to have_received(:save)
    geometry_launcher.close
    expect(geometry_store).to have_received(:save).with(proposal).once
    expect(geometry_launcher.window_geometry_changed(event)).to be_nil
    expect(geometry_store).to have_received(:save).once
  end

  it 'moves the acting viewer to the character form on Edit Character and back to the list' do
    connection = Class.new do
      attr_reader :viewer_id, :sent

      def initialize
        @viewer_id = 'launcher-viewer'
        @sent = Queue.new
      end

      def send_text(payload, **)
        message = JSON.parse(payload)
        @sent << message if message['type'] == 'render'
        true
      end

      def close = nil
      def alive? = true
    end.new
    service = Lich::WebUI::Service.new
    edit_launcher = described_class.new(
      data_dir: '/fixture', catalog: catalog, service: service, on_launch: proc {}, browser_open: proc { true },
      frontend_locator: WebUISpecSupport::Launcher::ReduxFrontendLocator
    )
    edit_launcher.start
    page = service.registry.pages_for(edit_launcher).fetch(0)
    address = service.registry.address_for(page)
    service.runtime.handle(connection, type: 'attach', page: address, version: Lich::WebUI::Contract::VERSION)
    render = connection.sent.pop(timeout: 2)
    find_sent = lambda do |node, suffix|
      next node if node['cid'].end_with?(suffix)

      node['children'].each do |child|
        found = find_sent.call(child, suffix)
        break found if found
      end.then { |found| found.is_a?(Hash) ? found : nil }
    end
    dispatch = lambda do |suffix, event, payload|
      service.runtime.handle(connection, type: 'event', page: address, generation: render['generation'],
                                         cid: find_sent.call(render['tree'], suffix)['cid'], event: event, payload: payload)
    end
    # Sends one event and keeps the first later render the block accepts.
    act = lambda do |suffix, event, payload = {}, &accepted|
      dispatch.call(suffix, event, payload)
      loop do
        render = connection.sent.pop(timeout: 2) or raise "no render after #{suffix} #{event}"
        break if accepted.call(render['tree'])
      end
    end
    selected_tab = ->(root) { find_sent.call(root, 'tabs:account-management-tabs')['props']['selected'] }

    act.call('table:accounts-table', 'selection_change', { rows: ['entry-0'] }) do |root|
      !find_sent.call(root, 'button:accounts-edit')['props']['disabled']
    end
    expect(selected_tab.call(render['tree'])).to eq(0)

    act.call('button:accounts-edit', 'activate') { |root| selected_tab.call(root) == 1 }
    field = ->(suffix) { find_sent.call(render['tree'], suffix)['props']['value'] }
    saved_values = -> { %w[text_input:character-name select:character-game select:character-frontend].map(&field) }
    expect(saved_values.call).to eq(%w[Aldor GS3 stormfront])

    act.call('button:character-back', 'activate') { |root| selected_tab.call(root).zero? }
    expect(find_sent.call(render['tree'], 'button:accounts-edit')['props']['disabled']).to be(true)
    # A row left highlighted could not be chosen again: clicking it sends nothing.
    expect(find_sent.call(render['tree'], 'table:accounts-table')['props']['selected']).to eq([])

    [['entry-1', %w[Bera DR wizard]], ['entry-0', %w[Aldor GS3 stormfront]]].each do |key, expected|
      act.call('table:accounts-table', 'selection_change', { rows: [key] }) do |root|
        !find_sent.call(root, 'button:accounts-edit')['props']['disabled']
      end
      act.call('button:accounts-edit', 'activate') { |root| selected_tab.call(root) == 1 }
      expect(saved_values.call).to eq(expected)
      act.call('button:character-back', 'activate') { |root| selected_tab.call(root).zero? }
    end
  ensure
    edit_launcher&.close
    service&.stop
  end

  it 'saves the geometry the browser reports through the runtime' do
    connection_class = Class.new do
      attr_reader :viewer_id, :sent

      def initialize
        @viewer_id = 'launcher-viewer'
        @sent = []
      end

      def send_text(payload, **)
        @sent << JSON.parse(payload)
        true
      end

      def close = nil
      def alive? = true
    end
    Dir.mktmpdir do |data_dir|
      store = Lich::Common::WebUILauncher::WindowGeometryStore.new(data_dir: data_dir)
      geometry_launcher = described_class.new(
        data_dir: '/fixture', catalog: catalog, on_launch: proc {}, browser_open: proc { true }, geometry_store: store
      )
      reported = Queue.new
      allow(geometry_launcher).to receive(:window_geometry_changed).and_wrap_original do |original, event|
        original.call(event).tap { |result| reported << result }
      end
      registry = Lich::WebUI::Registry.new
      dispatcher = Lich::WebUI::Dispatcher.new
      runtime = Lich::WebUI::Runtime.new(registry: registry, dispatcher: dispatcher, viewers: Lich::WebUI::ViewerStore.new)
      page = registry.register(geometry_launcher.send(:build_page))
      connection = connection_class.new
      address = registry.address_for(page)
      runtime.handle(connection, type: 'attach', page: address, version: '2.5.0')
      # The browser reports geometry as this hidden field's change, so send that
      # event the way a browser does, not by calling the launcher directly.
      outcome = runtime.handle(
        connection, type: 'event', page: address, generation: connection.sent.last['generation'],
                    cid: find(page.render.tree, 'text_input:window-geometry').cid, event: 'change',
                    payload: { value: '{"width":1000,"height":760,"position":[-80,60]}' }
      )

      expect(outcome).to eq(:queued)
      expect(reported.pop(timeout: 2)).to eq(width: 1000, height: 760, position: [-80, 60])
      geometry_launcher.close
      expect(store.load).to eq(width: 1000, height: 760, position: [-80, 60])
    ensure
      dispatcher&.shutdown
    end
  end

  it 'preserves the GTK GUI Settings toggle and its setting order' do
    settings_toggle = find(tree, 'toggle:gui-settings-toggle')
    settings = find(tree, 'group:gui-settings')
    controls = settings.each.select { |component| component.type == :toggle }

    expect(settings_toggle.props).to include(label: 'GUI Settings', checked: false)
    expect(controls.map { |control| control.props[:label] })
      .to eq(['Dark Theme', 'Tab Layout', 'AutoSort', 'Multi-Launch'])
    expect(find(tree, 'stack:gui-settings-options').props[:hidden]).to be(true)
  end

  it 'preserves manual credentials, character list, launch options, and Play workflow order' do
    manual = find(tree, 'stack:manual-panel')
    groups = manual.children.select { |component| component.type == :group }

    expect(groups.map { |group| group.props[:label] }).to eq(['Credentials', 'Character', 'Launch Options'])
    expect(groups[0].each.map(&:type)).to include(:text_input, :password_input)
    expect(groups[1].each.map(&:type)).to include(:table)
    expect(find(groups[2], 'button:manual-play').props[:label]).to eq('Play')
    expect(launcher.send(:build_page).render.facilities[:accelerators])
      .to contain_exactly(hash_including(keys: 'enter', target: a_string_ending_with('button:manual-connect')))
  end

  it 'offers catalog frontends with detection status, hides custom fields, and right-aligns disabled Play' do
    manual = find(tree, 'stack:manual-panel')
    frontend = find(manual, 'select:manual-frontend')
    custom_fields = find(manual, 'stack:manual-custom-fields')
    play = find(manual, 'button:manual-play')
    play_columns = find(manual, 'columns:manual-play-actions')

    expect(frontend.props[:options]).to include(
      { value: 'stormfront', label: 'Wrayth (detected)' }, { value: 'saga', label: 'Saga (detected)' },
      { value: 'wizard', label: 'Wizard (unavailable)' }
    )
    expect(custom_fields.props[:hidden]).to be(true)
    expect(play.props[:disabled]).to be(true)
    expect(play.slot).to eq('1')
    expect(play_columns.props).to include(count: 2, weights: [4, 1])
  end

  it 'reveals custom inputs only when the custom launch checkbox is checked' do
    event = Struct.new(:payload).new({ value: true })
    launcher.manual_option_changed(event, :custom_enabled)

    expect(find(launcher.send(:build_page).render.tree, 'stack:manual-custom-fields').props[:hidden]).to be(false)
  end

  it 'preserves account-management nested tabs and back/primary action pairing' do
    tabs = find(tree, 'tabs:account-management-tabs')
    character_actions = find(tree, 'group:character-form-section').children.last
    account_actions = find(tree, 'group:account-form-section').children.last

    expect(tabs.props[:names]).to eq(['Accounts', 'Add Character', 'Add Account', 'Encryption Management'])
    expect(tabs.props[:presentation_role]).to eq('inset')
    expect(character_actions.children.map { |button| button.props[:label] }).to eq(['Back to Accounts', 'Add Character'])
    expect(account_actions.children.map { |button| button.props[:label] }).to eq(['Back to Accounts', 'Add Account'])
  end

  it 'uses the same catalog frontend choices in account-management forms' do
    character_frontend = find(tree, 'select:character-frontend')
    account_frontend = find(tree, 'select:account-frontend')

    expect(character_frontend.props[:options]).to include(
      { value: 'stormfront', label: 'Wrayth (detected)' }, { value: 'wizard', label: 'Wizard (unavailable)' }
    )
    expect(account_frontend.props[:options]).to eq(character_frontend.props[:options])
  end

  it 'shows all three encryption modes and an actionable keychain-unavailable state' do
    unavailable = described_class.new(
      data_dir: '/fixture', catalog: WebUISpecSupport::Launcher::ReduxCatalogFixture.new(entries: entries, keychain: false),
      on_launch: proc {}, browser_open: proc { true }
    )
    rendered = unavailable.send(:build_page).render.tree
    section = find(rendered, 'group:encryption-section')
    mode = section.each.find { |component| component.type == :radio }

    expect(mode.props[:options].map { |option| option[:value] }).to eq(%w[plaintext standard enhanced])
    expect(section.each.map { |component| component.props[:content] }.compact).to include('Secure keychain unavailable.')
  end

  it 'defaults to Manual Entry when there are no saved entries' do
    empty = described_class.new(
      data_dir: '/fixture', catalog: WebUISpecSupport::Launcher::ReduxCatalogFixture.new, on_launch: proc {}, browser_open: proc { true }
    )
    rendered = empty.send(:build_page).render.tree

    expect(find(rendered, 'tabs:launcher-tabs').props[:selected]).to eq(1)
  end

  [true, false].each do |custom_recovery|
    it "stops loudly with #{custom_recovery ? 'custom' : 'default'} recovery instead of an ordinary browser tab" do
      registry = instance_double(Lich::WebUI::Registry, register: nil)
      service = instance_double(
        Lich::WebUI::Service,
        registry: registry,
        runtime: instance_double(Lich::WebUI::Runtime),
        start: nil,
        refresh: nil,
        launch_url: 'http://127.0.0.1:1234/auth?token=redacted',
        terminate_owner: nil,
        stop: nil
      )
      recovery = []
      allow(Lich).to receive(:msgbox) { |args| recovery << args.fetch(:message) }
      failed = described_class.new(
        data_dir: '/fixture', catalog: catalog, service: service, on_launch: proc {}, browser_open: proc { false },
        recovery: custom_recovery ? ->(message) { recovery << message } : nil
      )

      expect { failed.start }.to raise_error(Lich::WebUI::Error, /dedicated launcher window failed/)
      expect(failed.lifecycle).to eq(:closed)
      expect(recovery).to contain_exactly(match(/ERROR:.*WebUI host.*launcher has stopped/))
    end
  end

  it 'preserves the startup error and completes cleanup when recovery and logging both fail' do
    registry = instance_double(Lich::WebUI::Registry, register: nil)
    service = instance_double(
      Lich::WebUI::Service, registry: registry, runtime: instance_double(Lich::WebUI::Runtime),
      start: nil, refresh: nil, launch_url: 'http://127.0.0.1:1234/auth?token=redacted',
      terminate_owner: nil, stop: nil
    )
    startup_error = Lich::WebUI::Error.new('host failed')
    failed = described_class.new(
      data_dir: '/fixture', catalog: catalog, service: service, on_launch: proc {},
      browser_open: proc { raise startup_error }, recovery: proc { raise IOError, 'notifier failed' },
      logger: proc { raise IOError, 'logger failed' }
    )

    expect { failed.start }.to(raise_error { |error| expect(error).to equal(startup_error) })
    expect(service).to have_received(:terminate_owner).with(failed)
    expect(service).to have_received(:stop)
    expect(failed.lifecycle).to eq(:closed)
  end
end
