# frozen_string_literal: true

require_relative '../../spec_helper'
require 'timeout'
require 'webui'

RSpec.describe 'WebUI script window lifecycle' do
  let(:opened) { [] }
  let(:terminated) { [] }
  let(:service) do
    Lich::WebUI::Service.new(
      browser_open: lambda { |_url, **options| opened << options; options[:on_start].call(opened.length); true },
      browser_terminate: ->(signal, pid) { terminated << [signal, pid] }
    )
  end

  def page(owner = Object.new, &closed)
    result = service.registry.register(Lich::WebUI::Page.new(
      owner: owner, id: 'panel', title: 'Panel', on: { close: closed || proc {} }
    ) { text(key: 'label', content: 'Running') })
    result.bind_runtime(service.runtime)
    service.refresh(result)
    result
  end

  after { service.stop }

  it 'owns the page selector, reuses it, and includes it in shutdown' do
    expect(Lich::WebUI::BrowserLauncher).not_to receive(:open)
    Lich::WebUI.service = service
    Lich::WebUI.configure_presentation(enabled: true)
    service.start
    2.times { expect(Lich::WebUI.open).to be(true) }
    expect(opened.size).to eq(1)
    expect(service).to be_pending_windows
    service.stop
    expect(terminated).to eq([[OS.windows? ? 'KILL' : 'TERM', 1]])
    expect(service).not_to be_pending_windows
  ensure
    Lich::WebUI.configure_presentation(enabled: nil)
    Lich::WebUI.reset!
  end

  it 'opens a script window as one whose page moves itself back onto a display' do
    launched = []
    allow(Lich::WebUI::BrowserLauncher).to receive(:open) { |url, **options| launched << [url, options]; true }
    geometry = { width: 640, height: 480, position: [-32_000, -32_000] }
    window = Lich::WebUI::BrowserWindow.new(on_close: proc {})

    expect(window.open('http://127.0.0.1/', geometry: geometry)).to be(true)
    expect(launched).to match([['http://127.0.0.1/', include(geometry: geometry, self_placing: true)]])
  end

  it 'routes rendered native and shim presentation through the owned window controller' do
    controller = instance_double(Lich::WebUI::WindowPresentation::Controller, start: nil, update: nil, close: nil)
    allow(Lich::WebUI::WindowPresentation).to receive(:available?).and_return(true)
    allow(Lich::WebUI::WindowPresentation::Controller).to receive(:new).and_return(controller)
    alpha = 0.5
    target = service.registry.register(
      Lich::WebUI::Page.new(owner: Object.new, id: 'opacity', title: 'Opacity', props: { presentation: { always_on_top: true } }) do
        presentation(opacity: alpha)
      end
    )
    service.refresh(target)
    service.start
    service.open(target)
    expect(controller).to have_received(:start).with(1)
    expect(controller).to have_received(:update).with(target.last_render)
    expect(service.window_host(target).presentation_support).to include(opacity: true)
    alpha = 0.8
    service.runtime.refresh(target)
    expect(controller).to have_received(:update).with(target.last_render)
    expect(target.last_render.facilities[:presentation][:opacity]).to eq(0.8)
    service.runtime.close_page(target)
    expect(controller).to have_received(:close)
    expect(service.window_host(target)).to be_nil
  end

  it 'closes only the requested page window and leaves the server and other owner working' do
    first = page
    second = page
    service.start
    service.open(first, geometry: { width: 196, height: 254, position: [20, 30] })
    service.open(second)
    service.runtime.close_page(first)

    expect(opened.first[:geometry]).to eq(width: 196, height: 254, position: [20, 30])
    expect(terminated).to eq([[OS.windows? ? 'KILL' : 'TERM', 1]])
    expect(service.registry.pages_for(second.owner)).to eq([second])
    expect(service.server).to be_running
  end

  it 'reports the OS window close once, even without a connected viewer' do
    closed = Queue.new
    target = page { |event| closed << event }
    service.start
    service.open(target)
    opened.first[:on_exit].call
    opened.first[:on_exit].call

    event = Timeout.timeout(2) { closed.pop }
    expect(event.event).to eq(:close)
    expect(event.payload).to eq(reason: :user)
    expect(closed).to be_empty
    service.runtime.close_page(target)
    expect(terminated).to be_empty
  end

  it 'closes an owners windows on termination without delivering another user close callback' do
    closed = []
    target = page { closed << true }
    service.start
    service.open(target)
    service.terminate_owner(target.owner)
    opened.first[:on_exit].call

    expect(terminated).to eq([[OS.windows? ? 'KILL' : 'TERM', 1]])
    expect(closed).to be_empty
    expect(service.registry.size).to eq(0)
  end

  # Pagehide (detach) from each viewer, then process exit. Every close queued
  # behind the first has run once the owner dispatcher reaches the barrier.
  # @param viewer_ids [Array<String>] viewers that attach and then detach
  # @return [Array<Lich::WebUI::Runtime::EventContext>] every close the owner observed
  def closes_after_pagehide(viewer_ids)
    closes = []
    closed = Queue.new
    target = page { |event| closes << event; closed << event }
    service.start
    service.open(target)
    address = service.registry.address_for(target)
    viewer_ids.each do |viewer_id|
      sent = []
      connection = Object.new
      connection.define_singleton_method(:viewer_id) { viewer_id }
      connection.define_singleton_method(:send_text) { |payload, **| sent << JSON.parse(payload) }
      service.runtime.handle(connection, type: 'attach', page: address, version: '2.7.0')
      service.runtime.handle(connection, type: 'detach', page: address, generation: sent.last.fetch('generation'))
    end
    opened.first[:on_exit].call
    Timeout.timeout(2) { closed.pop }
    barrier = Queue.new
    service.runtime.dispatch(owner: target.owner) { barrier << true }
    expect(barrier.pop(timeout: 2)).to be(true)
    expect(closed).to be_empty
    closes
  ensure
    service.runtime.instance_variable_get(:@dispatcher).shutdown_owner(target.owner) if target
  end

  it 'delivers only one user close when pagehide precedes process exit' do
    expect(closes_after_pagehide(%w[test-viewer]).size).to eq(1)
  end

  it 'delivers only one user close when every attached viewer sends pagehide before process exit' do
    expect(closes_after_pagehide(%w[test-viewer second-viewer]).size).to eq(1)
  end

  it 'closes a process that finishes opening after the page was removed' do
    # Removing the page waits START_SETTLE_SECONDS for the parked opener;
    # 0.2 s keeps that sequence without spending 2 s in it.
    stub_const('Lich::WebUI::BrowserWindow::START_SETTLE_SECONDS', 0.2)
    target = page
    entered = Queue.new
    release = Queue.new
    allow(Lich::WebUI::BrowserWindow).to receive(:new).and_wrap_original do |original, **options|
      original.call(**options.merge(opener: lambda { |_url, **callbacks|
        entered << true
        release.pop
        callbacks[:on_start].call(77)
        true
      }))
    end
    service.start
    opening = Thread.new { service.open(target) }
    Timeout.timeout(2) { entered.pop }
    service.runtime.close_page(target)
    release << true
    expect(opening.join(2)).to eq(opening), 'opening worker did not finish after the page was removed within 2 seconds'
    opening.value
    expect(terminated).to eq([[OS.windows? ? 'KILL' : 'TERM', 77]])
  ensure
    release << true if release
    opening.kill if opening&.alive?
    opening&.join(2)
  end

  it 'does not open another process for a page that already has a window' do
    target = page
    service.start
    2.times { service.open(target) }
    expect(opened.size).to eq(1)
  end

  it 'uses the published page size and position when the caller supplies no geometry override' do
    target = service.registry.register(Lich::WebUI::Page.new(
      owner: Object.new, id: 'sized', title: 'Sized', props: { size: [340, 144], position: [10, 28] }
    ) {})
    service.refresh(target)
    service.start
    service.open(target)
    expect(opened.first[:geometry]).to eq(width: 340, height: 144, position: [10, 28])
  end

  it 'advertises and delivers real root configure events before close, retaining the last measurement' do
    observed = Queue.new
    target = service.registry.register(Lich::WebUI::Page.new(
      owner: Object.new, id: 'geometry', title: 'Geometry',
      on: { configure: proc { |event| observed << event.payload }, close: proc {} }
    ) {})
    service.refresh(target)
    sent = []
    connection = Object.new
    connection.define_singleton_method(:viewer_id) { 'geometry-viewer' }
    connection.define_singleton_method(:send_text) { |payload, **| sent << JSON.parse(payload) }
    address = service.registry.address_for(target)
    service.runtime.handle(connection, type: 'attach', page: address, version: Lich::WebUI::Contract::VERSION)
    render = sent.last
    expect(render.fetch('bindings').fetch('page:geometry')).to include('configure')
    measurement = { width: 444, height: 333, position: [-800, 45] }
    service.runtime.handle(connection, type: 'event', page: address, cid: 'page:geometry',
                           generation: render.fetch('generation'), event: 'configure', payload: measurement)
    expect(Timeout.timeout(2) { observed.pop }).to eq(measurement)
    service.runtime.close_page(target)
    expect(target.window_geometry).to eq(measurement)
  end

  it 'reopens each of three owners on a new address while the others keep running' do
    active = Array.new(3) { page }
    service.start
    active.each { |target| service.open(target) }
    original_addresses = active.map { |target| service.registry.address_for(target) }

    3.times do |index|
      owner = active[index].owner
      service.terminate_owner(owner)
      expect(terminated).to eq((1..index + 1).map { |pid| [OS.windows? ? 'KILL' : 'TERM', pid] })
      # Restarting a script creates a new lifetime identity; the old owner stays retired.
      active[index] = page
      service.open(active[index])
      expect(service.registry.address_for(active[index])).not_to eq(original_addresses[index])
      expect(active.map { |target| service.registry.fetch_address(service.registry.address_for(target)) }).to eq(active)
      expect(service.server).to be_running
    end
    expect(opened.length).to eq(6)
  end

  it 'saves final detach geometry even when a refresh overtakes the viewer, without closing the page' do
    events = Queue.new
    target = service.registry.register(Lich::WebUI::Page.new(
      owner: Object.new, id: 'final', title: 'Final',
      on: { configure: proc { |event| events << event.event }, detach: proc { |event| events << event.event },
            close: proc { |event| events << event.event } }
    ) {})
    service.refresh(target)
    sent = []
    connection = Object.new
    connection.define_singleton_method(:viewer_id) { 'final-viewer' }
    connection.define_singleton_method(:alive?) { true }
    connection.define_singleton_method(:send_text) { |payload, **| sent << JSON.parse(payload) }
    address = service.registry.address_for(target)
    service.runtime.handle(connection, type: 'attach', page: address, version: Lich::WebUI::Contract::VERSION)
    previous_generation = sent.last.fetch('generation')
    service.refresh(target)
    measurement = { width: 501, height: 302, position: [-700, 40] }
    service.runtime.handle(connection, type: 'detach', page: address, generation: previous_generation, geometry: measurement)
    expect(Timeout.timeout(2) { [events.pop, events.pop] }).to eq(%i[configure detach])
    expect(target.window_geometry).to eq(measurement)
    expect(service.registry.address_for(target)).to eq(address)
  end

  it 'keeps a modal open on a stale detach while another viewer keeps its owner connected' do
    target = page
    connections = %w[first second].map do |id|
      connection = Struct.new(:viewer_id, :sent) do
        # Keeps this transport attached while another viewer closes the modal.
        # @return [Boolean] true for this connected fixture
        def alive? = true

        # Captures decoded server frames so the test can reuse an old generation.
        # @param payload [String] outbound JSON frame
        # @return [Array<Hash>] accumulated frames
        def send_text(payload, **) = sent << JSON.parse(payload)
      end.new(id, [])
      service.runtime.handle(connection, type: 'attach', page: service.registry.address_for(target))
      connection
    end
    future = service.modal(owner: target.owner, id: 'notice', title: 'Notice',
                           buttons: [{ id: 'ok', label: 'OK' }], no_viewer: :abort)
    modal = service.registry.fetch(target.owner, 'notice')
    address = service.registry.address_for(modal)
    connections.each { |connection| service.runtime.handle(connection, type: 'attach', page: address) }
    previous_generation = connections.first.sent.last.fetch('generation')
    service.refresh(modal)

    # In-window modals send no OS geometry with pagehide; their detach must
    # survive a render overtaking the closing browser, just like the root's.
    result = service.runtime.handle(connections.first, type: 'detach', page: address, generation: previous_generation)

    expect(result).to eq(:detached)
    expect(future).not_to be_resolved
    expect(service.modals.pending_count).to eq(1)
    expect(service.runtime.viewers_present?(target.owner)).to be(true)
  end

  it 'does not save unusable host geometry for pages that own configure handling' do
    store = instance_double(Lich::WebUI::WindowGeometryStore)
    service.instance_variable_set(:@geometry_store, store)
    expect(store).not_to receive(:read)
    expect(store).not_to receive(:save)
    target = service.registry.register(Lich::WebUI::Page.new(
      owner: Struct.new(:name).new('geometry-owner'), id: 'script-window', title: 'Script geometry',
      props: { size: [340, 240] }, on: { configure: proc {} }
    ) {})
    service.refresh(target)
    service.start
    service.open(target)
    expect(opened.last[:geometry]).to include(width: 340, height: 240)
    target.observe_window_geometry(width: 500, height: 400, position: [1, 2])
    service.close_window(target)
  end

  it 'restores a resized form ahead of its first-run defaults but respects an explicit script override' do
    store = instance_double(Lich::WebUI::WindowGeometryStore)
    service.instance_variable_set(:@geometry_store, store)
    saved = { width: 720, height: 480, position: [-500, 80] }
    allow(store).to receive(:read).and_return(saved)
    allow(store).to receive(:save)
    target = service.registry.register(Lich::WebUI::Page.new(
      owner: Object.new, id: 'defaults', title: 'Defaults', props: { size: [600, 400] }
    ) {})
    service.refresh(target)
    service.start
    service.open(target)
    expect(opened.first[:geometry]).to eq(saved)
    expect(target.render.tree.props).to include(size: [720, 480], position: [-500, 80])
    other = page
    explicit = { width: 300, height: 200, position: [10, 20] }
    service.open(other, geometry: explicit)
    expect(opened.last[:geometry]).to eq(explicit)
  end
end
