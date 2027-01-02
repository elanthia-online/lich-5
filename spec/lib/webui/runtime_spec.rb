# frozen_string_literal: true

require_relative '../../spec_helper'
require 'webui'
require 'timeout'

WebUIRuntimeSpecConnection = Class.new do
  attr_reader :viewer_id

  def initialize(viewer_id)
    @viewer_id = viewer_id
    @sent = []
    @keys = []
    @orders = []
    @closed = false
    @mutex = Mutex.new
  end

  def send_text(payload, supersedes: nil, order: nil)
    @mutex.synchronize do
      @sent << JSON.parse(payload)
      @keys << supersedes
      @orders << order
    end
    true
  end

  def close
    @mutex.synchronize { @closed = true }
  end

  def sent = @mutex.synchronize { @sent.dup }
  def keys = @mutex.synchronize { @keys.dup }
  def orders = @mutex.synchronize { @orders.dup }
  def closed? = @mutex.synchronize { @closed }
  def alive? = !closed?
end

RSpec.describe Lich::WebUI::Runtime do
  let(:owner) { Object.new }
  let(:registry) { Lich::WebUI::Registry.new }
  let(:dispatcher) { Lich::WebUI::Dispatcher.new }
  let(:viewers) { Lich::WebUI::ViewerStore.new }
  let(:runtime) { described_class.new(registry: registry, dispatcher: dispatcher, viewers: viewers) }
  let(:first_connection) { WebUIRuntimeSpecConnection.new('connection-one') }
  let(:second_connection) { WebUIRuntimeSpecConnection.new('connection-two') }

  after { dispatcher.shutdown }

  def attach(connection, page)
    address = registry.address_for(page)
    runtime.handle(connection, type: 'attach', page: address, version: '2.5.0')
    [address, connection.sent.last]
  end

  [
    ['accepted proposal', ['b'], ['b'], nil, 0, ['b']],
    ['no-op proposal', ['a'], ['a'], nil, 0, ['a']],
    ['veto', ['b'], ['a'], nil, 1, ['a']],
    ['modified proposal', ['a'], ['b'], nil, 1, ['b']],
    ['guard failure', ['b'], ['b'], :guard, 1, ['a']],
    ['validation failure', ['b'], ['missing'], nil, 1, ['a']],
    ['update failure', ['b'], ['b'], :update, 1, ['a']],
    ['callback failure', ['b'], ['b'], :callback, 1, ['b']],
  ].each do |name, requested, decision, failure, refresh_count, final_rows|
    it "PR63 refreshes guarded selection appropriately after #{name}" do
      refreshes, calls = [], []
      allow(runtime).to receive(:schedule_refresh) { |page| refreshes << page.id }
      allow(viewers).to receive(:update).and_raise(Lich::WebUI::Error, 'update failure') if failure == :update
      callback = proc do |context|
        calls << context.payload[:rows]
        raise 'changed callback failure' if failure == :callback
      end
      callback.define_singleton_method(:prepare_selection) do |_context|
        raise 'guard failure' if failure == :guard
        { rows: decision }
      end
      page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'guard-refresh', title: 'Guard refresh') do
        table(key: 'choices', columns: [{ key: 'name', label: 'Name' }],
              rows: [{ key: 'a', cells: { name: 'A' } }, { key: 'b', cells: { name: 'B' } }],
              selection: :single, selected: ['a'], on: { selection_change: callback })
      end)
      address, frame = attach(first_connection, page)
      component = page.last_render.tree.children.first
      refreshes.clear
      runtime.handle(first_connection, type: 'event', page: address, generation: frame['generation'],
                     cid: component.cid, event: 'selection_change', payload: { rows: requested })
      finished = Queue.new
      runtime.dispatch(owner: owner) { finished << true }
      expect(finished.pop(timeout: 2)).to be(true)
      viewer = viewers.attachments_for(page).first
      expect(viewers.property(viewer, component, :selected)).to eq(final_rows)
      expect(refreshes.length).to eq(refresh_count)
      expect(calls).to eq(final_rows == ['a'] ? [] : [final_rows])
    end
  end

  it 'PR63 retains callback-authored refreshes without adding a redundant selection repaint' do
    refreshes = []
    allow(runtime).to receive(:schedule_refresh) { |page| refreshes << page.id }
    callback = proc do |context|
      status = context.page.last_render.tree.children.find { |node| node.type == :text }
      context.page.set(status.cid, :content, 'Changed')
    end
    callback.define_singleton_method(:prepare_selection) { |context| context.payload }
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'guard-mutation', title: 'Guard mutation') do
      table(key: 'choices', columns: [{ key: 'name', label: 'Name' }],
            rows: [{ key: 'a', cells: { name: 'A' } }, { key: 'b', cells: { name: 'B' } }],
            selection: :single, selected: ['a'], on: { selection_change: callback })
      text(key: 'status', content: 'Initial')
    end)
    address, frame = attach(first_connection, page)
    component = page.last_render.tree.children.first
    refreshes.clear
    runtime.handle(first_connection, type: 'event', page: address, generation: frame['generation'],
                   cid: component.cid, event: 'selection_change', payload: { rows: ['b'] })
    finished = Queue.new
    runtime.dispatch(owner: owner) { finished << true }
    expect(finished.pop(timeout: 2)).to be(true)
    expect(refreshes).to eq(['guard-mutation'])
    expect(page.last_render.tree.children.last.then { |node| page.get(node.cid, :content) }).to eq('Changed')
  end

  it 'commits only validated guarded selections on the owner worker and retains state after guard failures' do
    calls = Queue.new
    seen = []
    decision = ['b']
    store = viewers
    callback = proc { |context| calls << context.payload[:rows] }
    callback.define_singleton_method(:prepare_selection) do |context|
      attachment = store.attachment_for_viewer(context.page, context.viewer_id)
      seen << store.property(attachment, context.component, :selected)
      raise 'guard failure' if decision == :raise
      { rows: decision }
    end
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'guarded', title: 'Guarded') do
      table(key: 'choices', columns: [{ key: 'name', label: 'Name' }],
            rows: [{ key: 'a', cells: { name: 'A' } }, { key: 'b', cells: { name: 'B' } }],
            selection: :single, selected: ['a'], on: { selection_change: callback })
    end)
    address, _frame = attach(first_connection, page)
    component = page.last_render.tree.children.first
    viewer = viewers.attachments_for(page).first
    submit = lambda do |rows|
      latest = first_connection.sent.reverse.find { |message| message['type'] == 'render' }
      runtime.handle(first_connection, type: 'event', page: address, generation: latest['generation'],
                     cid: component.cid, event: 'selection_change', payload: { rows: rows })
    end
    barrier = lambda do
      finished = Queue.new
      runtime.dispatch(owner: owner) { finished << true }
      expect(finished.pop(timeout: 2)).to be(true)
    end
    expect(submit.call(['b'])).to eq(:queued)
    barrier.call
    expect(calls.pop(timeout: 2)).to eq(['b'])
    expect(seen).to eq([['a']])
    expect(viewers.property(viewer, component, :selected)).to eq(['b'])
    decision = ['missing']
    submit.call(['a'])
    barrier.call
    expect(viewers.property(viewer, component, :selected)).to eq(['b'])
    decision = :raise
    submit.call(['a'])
    barrier.call
    expect(viewers.property(viewer, component, :selected)).to eq(['b'])
    expect(calls).to be_empty
  end

  it 'refuses events through disabled ancestors or a hidden window and accepts them after restoration' do
    received = Queue.new
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'disabled', title: 'Disabled') do
      stack(key: 'parent', disabled: true) do
        button(key: 'go', label: 'Go', on: { activate: ->(_) { received << true } })
      end
    end)
    address, frame = attach(first_connection, page)
    parent = frame['tree']['children'].first
    button = parent['children'].first
    submit = lambda do
      frame = first_connection.sent.reverse.find { |message| message['type'] == 'render' }
      runtime.handle(first_connection, type: 'event', page: address, generation: frame['generation'],
                     cid: button['cid'], event: 'activate', payload: {})
    end
    expect(submit.call).to eq(:refused)
    expect(received).to be_empty
    page.set(parent['cid'], :disabled, false)
    runtime.refresh(page)
    expect(submit.call).to eq(:queued)
    expect(received.pop(timeout: 2)).to be(true)
    page.set(page.last_render.tree.cid, :presentation, { hidden: true })
    runtime.refresh(page)
    expect(submit.call).to eq(:refused)
    page.set(page.last_render.tree.cid, :presentation, { hidden: false })
    runtime.refresh(page)
    expect(submit.call).to eq(:queued)
    expect(received.pop(timeout: 2)).to be(true)
  end

  it 'delivers lifecycle callbacks through disabled ancestors and a hidden page' do
    received = Queue.new
    callback = ->(event) { received << event.event }
    page = Lich::WebUI::Page.new(owner: owner, id: 'lifecycle', title: 'Lifecycle',
                                 props: { presentation: { hidden: true }, disabled: true }) do
      group(key: 'menu', menu: :context, on: { dismiss: callback }) {}
      text_input(key: 'field', value: '', on: { focus: callback, change: callback })
      textarea(key: 'notes', value: 'Retained', on: { blur: callback })
      group(key: 'surface', pointer_events: true, on: { pointer_press: callback }) {}
    end
    registry.register(page)
    address, frame = attach(first_connection, page)
    payloads = [[:dismiss, {}], [:focus, {}], [:blur, { value: 'Retained' }],
                [:pointer_press, { x: 1, y: 2, button: 1, time: 0, state: 0 }]]
    frame['tree']['children'].zip(payloads).each do |node, (event, payload)|
      expect(runtime.handle(first_connection, type: 'event', page: address, generation: frame['generation'],
                            cid: node['cid'], event: event.to_s, payload: payload)).to eq(:queued)
      expect(received.pop(timeout: 2)).to eq(event)
    end
    expect(runtime.handle(first_connection, type: 'event', page: address, generation: frame['generation'],
                          cid: frame['tree']['children'][1]['cid'], event: 'change', payload: { value: 'Forged' })).to eq(:refused)
  end

  it 'delivers a hidden geometry field report and still refuses other hidden controls' do
    received = Queue.new
    report = ->(event) { received << event.payload[:value] }
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'geometry', title: 'Geometry') do
      text_input(key: 'window-geometry', value: '{}', hidden: true, max_length: 256, on: { change: report })
      text_input(key: 'window-content-geometry', value: '{}', hidden: true, max_length: 256, on: { change: report })
      text_input(key: 'other', value: '', hidden: true, on: { change: report })
      stack(key: 'disabled-field') do
        text_input(key: 'window-geometry', value: '{}', hidden: true, disabled: true, on: { change: report })
      end
      stack(key: 'hidden-parent', hidden: true) do
        text_input(key: 'window-geometry', value: '{}', hidden: true, on: { change: report })
      end
      stack(key: 'both-events') do
        text_input(key: 'window-geometry', value: '{}', hidden: true, on: { change: report, submit: report })
      end
    end)
    address, frame = attach(first_connection, page)
    change = lambda do |node, value|
      runtime.handle(first_connection, type: 'event', page: address, generation: frame['generation'],
                                       cid: node['cid'], event: 'change', payload: { value: value })
    end
    outer, content, other, disabled_field, hidden_parent, both_events = frame['tree']['children']

    expect(change.call(outer, '{"width":900}')).to eq(:queued)
    expect(received.pop(timeout: 2)).to eq('{"width":900}')
    expect(change.call(content, '{"width":800}')).to eq(:queued)
    expect(received.pop(timeout: 2)).to eq('{"width":800}')
    # Only the two reserved keys pass, and only when nothing else makes the field unavailable.
    expect(change.call(other, 'Forged')).to eq(:refused)
    expect(change.call(disabled_field['children'].first, '{"width":700}')).to eq(:refused)
    expect(change.call(hidden_parent['children'].first, '{"width":600}')).to eq(:refused)
    # A report is the field's change and nothing else: submit from the same field stays refused.
    both = both_events['children'].first
    expect(runtime.handle(first_connection, type: 'event', page: address, generation: frame['generation'],
                                            cid: both['cid'], event: 'submit', payload: {})).to eq(:refused)
    expect(change.call(both, '{"width":500}')).to eq(:queued)
    expect(received.pop(timeout: 2)).to eq('{"width":500}')
    expect(received).to be_empty
  end

  it 'refuses a geometry field report from a hidden window' do
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'hidden-geometry', title: 'Hidden',
                                                   props: { presentation: { hidden: true } }) do
      text_input(key: 'window-geometry', value: '{}', hidden: true, on: { change: proc {} })
    end)
    address, frame = attach(first_connection, page)

    expect(runtime.handle(first_connection, type: 'event', page: address, generation: frame['generation'],
                                            cid: frame['tree']['children'].first['cid'], event: 'change',
                                            payload: { value: '{"width":900}' })).to eq(:refused)
  end

  it 'acknowledges validated text input only to its originating viewer' do
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'search', title: 'Search') do
      text_input(key: 'query', value: '', change_mode: :input, on: { change: proc {} })
    end)
    address, frame = attach(first_connection, page)
    attach(second_connection, page)
    # Use the latest delivered generation for this viewer, independent of its peer.
    input = frame['tree']['children'].first
    expect(runtime.handle(first_connection, type: 'event', page: address, generation: frame['generation'],
                          cid: input['cid'], event: 'change', payload: { value: 'Dreaven' }, request: 7)).to eq(:queued)
    runtime.refresh(page)
    expect(first_connection.sent.last['input_requests']).to eq(input['cid'] => 7)
    expect(second_connection.sent.last['input_requests']).to be_empty
    frame = first_connection.sent.last
    expect(runtime.handle(first_connection, type: 'event', page: address, generation: frame['generation'],
                          cid: input['cid'], event: 'change', payload: { value: 123 }, request: 8)).to eq(:refused)
    runtime.refresh(page)
    expect(first_connection.sent.last['input_requests']).to eq(input['cid'] => 7)
  end

  it 'keys every render by its viewer attachment so a queued older render is superseded, and nothing else' do
    # A text change keeps the strict generation check, so the stale event below
    # is refused (and, for an older browser, answered with the page again).
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'keyed', title: 'Keyed') do
      text_input(key: 'query', value: '', change_mode: :input, on: { change: proc {} })
    end)
    address, frame = attach(first_connection, page)
    attach(second_connection, page)
    runtime.refresh(page)
    input = frame['tree']['children'].first
    runtime.handle(first_connection, type: 'event', page: address, generation: frame['generation'],
                                     cid: input['cid'], event: 'change', payload: { value: 'x' }, request: 3)

    first = viewers.fetch(connection_id: 'connection-one', address: address)
    second = viewers.fetch(connection_id: 'connection-two', address: address)
    first_connection.sent.zip(first_connection.keys, first_connection.orders).each do |message, key, order|
      if message['type'] == 'render'
        expect(key).to equal(first)
        expect(order).to eq(message['generation'])
      else
        expect(key).to be_nil
      end
    end
    expect(first_connection.sent.map { |message| message['type'] }).to include('refusal')
    expect(second_connection.keys.compact).to all(equal(second))
  end

  %i[text_input textarea].each do |kind|
    it "accepts delivered read-only #{kind} while preserving a newer server value and refusing forgeries" do
      received = Queue.new
      allow(runtime).to receive(:schedule_render)
      page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'readonly', title: 'Read only') do
        input = public_send(kind, key: 'text', value: 'Default', read_only: true)
        button(key: 'save', label: 'Save', submit: [input], on: {
          activate: ->(event) { received << event.submission[event.submission.cids.first] },
        })
      end)
      address, = attach(first_connection, page)
      attach(second_connection, page)
      first = viewers.fetch(connection_id: first_connection.viewer_id, address: address)
      second = viewers.fetch(connection_id: second_connection.viewer_id, address: address)
      input, button = page.last_render.tree.children
      page.set(input.cid, :value, 'Delivered override', viewer: first.viewer_id)
      runtime.refresh(page)
      render = first_connection.sent.last

      # Hold refresh scheduling so Save deterministically arrives after the server
      # write but before delivery. The authored default is not the wire value.
      page.set(input.cid, :value, 'Newest server value', viewer: first.viewer_id)
      viewers.snapshot(first) # Lifecycle capture must not rewrite delivery evidence.
      submit = lambda do |value|
        runtime.handle(first_connection, type: 'event', page: address, generation: render['generation'],
                       cid: button.cid, event: 'activate', payload: {}, submission: [value])
      end
      expect(submit.call('Default')).to eq(:refused)
      expect(submit.call('Forged')).to eq(:refused)
      expect(submit.call('Newest server value')).to eq(:refused)
      expect(submit.call('Delivered override')).to eq(:queued)
      expect(received.pop(timeout: 2)).to eq('Newest server value')
      expect(viewers.property(first, input, :value)).to eq('Newest server value')
      expect(viewers.property(second, input, :value)).to eq('Default')

      runtime.refresh(page)
      render = first_connection.sent.last
      expect(submit.call('Delivered override')).to eq(:refused)
      expect(submit.call('Newest server value')).to eq(:queued)
      expect(received.pop(timeout: 2)).to eq('Newest server value')
      runtime.handle(first_connection, type: 'detach', page: address)
      expect(first.delivered_read_only).to be_empty
    end
  end

  { 'CRLF' => "\r\n", 'lone CR' => "\r" }.each do |label, line_break|
    it "accepts browser-normalized #{label} text without changing server text or accepting edits" do
      received = Queue.new
      original = "First#{line_break}Second#{line_break}"
      allow(runtime).to receive(:schedule_render)
      page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'line-breaks', title: 'Read only') do
        input = textarea(key: 'text', value: original, read_only: true)
        button(key: 'save', label: 'Save', submit: [input], on: {
          activate: ->(event) { received << event.submission[event.submission.cids.first] },
        })
      end)
      address, render = attach(first_connection, page)
      attachment = viewers.fetch(connection_id: first_connection.viewer_id, address: address)
      input, button = page.last_render.tree.children
      submit = lambda do |text|
        runtime.handle(first_connection, type: 'event', page: address, generation: render['generation'],
                       cid: button.cid, event: 'activate', payload: {}, submission: [text])
      end
      # textarea.value sends LF even when its assigned server text contains CR.
      # Comparison may normalize that representation; storage and callbacks must not.
      expect(submit.call("First\nChanged\n")).to eq(:refused)
      expect(received).to be_empty
      expect(submit.call("First\nSecond\n")).to eq(:queued)
      expect(received.pop(timeout: 2)).to eq(original)
      expect(viewers.property(attachment, input, :value)).to eq(original)
      expect(attachment.delivered_read_only[input.cid]).to eq(original)

      latest = "New#{line_break}server text"
      page.set(input.cid, :value, latest, viewer: attachment.viewer_id)
      expect(submit.call("First\nSecond\n")).to eq(:queued)
      expect(received.pop(timeout: 2)).to eq(latest)
      expect(viewers.property(attachment, input, :value)).to eq(latest)
      expect(attachment.delivered_read_only[input.cid]).to eq(original)
      runtime.refresh(page)
      render = first_connection.sent.last
      expect(submit.call("First\nSecond\n")).to eq(:refused)
      expect(submit.call("New\nserver text")).to eq(:queued)
      expect(received.pop(timeout: 2)).to eq(latest)
    end
  end

  it 'continues seeding after stale targets and attributed invalid properties without reviving departed viewers' do
    warnings = []
    host = described_class.new(registry: registry, dispatcher: dispatcher, viewers: viewers,
                               logger: ->(level, message) { warnings << [level, message] })
    allow(host).to receive(:schedule_render)
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'seeds', title: 'Seeds') do
      textarea(key: 'text', value: 'Default')
    end)
    address = registry.address_for(page)
    host.handle(first_connection, type: 'attach', page: address)
    live = viewers.fetch(connection_id: first_connection.viewer_id, address: address)
    input = page.last_render.tree.children.first
    undelivered = viewers.attach(connection_id: 'waiting', address: address, page: page)
    departed = viewers.attach(connection_id: 'gone', address: address, page: page)
    viewers.deliver(departed, page.last_render)
    viewers.close(connection_id: 'gone', address: address)
    changes = [
      [undelivered.viewer_id, input.cid, :value, 'Not delivered'],
      [departed.viewer_id, input.cid, :value, 'Departed'],
      [live.viewer_id, 'removed-cid', :value, 'Stale'],
      [live.viewer_id, input.cid, :read_only, true],
      [live.viewer_id, input.cid, :missing, true],
      [live.viewer_id, input.cid, :value, Object.new],
      [live.viewer_id, input.cid, :value, 'Accepted'],
    ]
    expect { host.seed_viewer_properties(page, changes) }.not_to raise_error
    expect(viewers.property(live, input, :value)).to eq('Accepted')
    expect(undelivered.values).to be_empty
    expect(departed.values).to be_empty
    expect(warnings.length).to eq(3)
    expect(warnings).to all(satisfy { |level, message| level == :warning && message.include?('page=seeds') && message.include?("cid=#{input.cid}") })
    expect(host).to have_received(:schedule_render).with(page, owner: owner, delay: 0)
  end

  it 'queues every detach before notifying each distinct owner once' do
    owner_class = Struct.new(:name)
    first_owner = owner_class.new('same-name')
    second_owner = owner_class.new('same-name')
    queued, notifications = [], []
    completed = Queue.new
    host = described_class.new(registry: registry, dispatcher: dispatcher, viewers: viewers,
                               viewers_changed: ->(owner) { notifications << [owner.object_id, queued.dup] })
    allow(dispatcher).to receive(:enqueue).and_wrap_original do |original, **options, &work|
      queued << options[:page_id] if options[:event] == :detach
      original.call(**options, &work)
    end
    [first_owner, first_owner, second_owner].each_with_index do |page_owner, index|
      id = "page-#{index}"
      page = registry.register(Lich::WebUI::Page.new(owner: page_owner, id: id, title: 'Fixture',
                                                     on: { detach: ->(_event) { completed << id } }) {})
      host.handle(first_connection, type: 'attach', page: registry.address_for(page), version: Lich::WebUI::Contract::VERSION)
    end

    host.disconnect(first_connection)

    page_ids = %w[page-0 page-1 page-2]
    expect(notifications).to eq([[first_owner.object_id, page_ids], [second_owner.object_id, page_ids]])
    expect(Timeout.timeout(2) { Array.new(3) { completed.pop } }).to match_array(page_ids)
  end

  %i[shutdown refusal overflow].each do |termination|
    it "disposes a sensitive submission on #{termination} before its callback runs" do
      captured = []
      allow(Lich::WebUI::SensitiveValue).to receive(:viewer).and_wrap_original do |original, value|
        original.call(value).tap { |carrier| captured << carrier }
      end
      started = Queue.new
      release = Queue.new
      callbacks = []
      page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'cleanup', title: 'Cleanup') do
        password = password_input(key: 'password')
        button(key: 'save', label: 'Save', submit: [password], on: { activate: ->(_event) { callbacks << true } })
      end)
      address, render = attach(first_connection, page)
      dispatcher.enqueue(owner: owner, page_id: page.id, viewer_id: 'blocker', cid: 'blocker', event: :activate,
                         coalescable: false) do
        started << true
        release.pop(timeout: 2)
        dispatcher.shutdown_owner(owner) if termination == :shutdown
      end
      expect(started.pop(timeout: 2)).to be(true)
      if termination != :shutdown
        error = termination == :overflow ? Lich::WebUI::Dispatcher::OverflowError : Lich::WebUI::Error
        allow(dispatcher).to receive(:enqueue).and_raise(error, 'refused')
      end
      runtime.handle(first_connection, type: 'event', page: address, cid: render.dig('tree', 'children', 1, 'cid'),
                     event: 'activate', generation: render['generation'], payload: {}, submission: [+'synthetic-secret'])
      release << true
      Timeout.timeout(2) { Thread.pass until captured.first&.consumed? }
      expect(captured.size).to eq(1)
      expect(callbacks).to be_empty
    ensure
      release << true if release
    end
  end

  it 'permits spell-list transfers only between declared peers with an existing source row' do
    calls = Queue.new
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'spells', title: 'Spells') do
      table(key: 'available', transfer_group: 'spells', columns: [{ key: 'name', label: 'Spell' }],
            rows: [{ key: '101', cells: { 'name' => 'Spirit Warding I' } }])
      table(key: 'cast', transfer_group: 'spells', columns: [{ key: 'name', label: 'Spell' }], rows: [],
            on: { row_drop: proc { |event| calls << event.payload } })
      table(key: 'unrelated', transfer_group: 'other', columns: [{ key: 'name', label: 'Other' }],
            rows: [{ key: 'secret', cells: { 'name' => 'Unrelated row' } }])
    end)
    address, render = attach(first_connection, page)
    trees = page.last_render.tree.children.to_h { |child| [child.props[:key], child.cid] }
    drop = proc do |source, row|
      runtime.handle(first_connection, type: 'event', page: address, generation: render.fetch('generation'),
                     cid: trees.fetch('cast'), event: 'row_drop', payload: { source: trees.fetch(source), row: row })
    end
    drop.call('unrelated', 'secret')
    drop.call('available', 'missing')
    expect(calls).to be_empty
    drop.call('available', '101')
    expect(Timeout.timeout(2) { calls.pop }).to eq(source: trees.fetch('available'), row: '101')
  end

  context 'with a controlled resume clock' do
    let(:now) { [0.0] }
    let(:viewers) { Lich::WebUI::ViewerStore.new(clock: -> { now.first }) }

    it 'counts viewers only for the requested owner, keeping a disconnected viewer until its resume expires' do
      page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'map', title: 'Map') {})
      other_owner = Object.new
      expect(runtime.viewers_present?(owner)).to be false
      attach(first_connection, page)
      expect(runtime.viewers_present?(owner)).to be true
      expect(runtime.viewers_present?(other_owner)).to be false
      runtime.disconnect(first_connection)
      expect(runtime.viewers_present?(owner)).to be true
      now[0] += Lich::WebUI::ViewerStore::RECONNECT_WINDOW
      expect(runtime.viewers_present?(owner)).to be false
    end
  end

  [true, false].each do |process_first|
    it "settles retained-page modal policies after native close with process_first=#{process_first}" do
      coordinator = nil
      notifications, enqueued = [], []
      host = described_class.new(registry: registry, dispatcher: dispatcher, viewers: viewers,
                                 viewers_changed: lambda { |who|
                                   notifications << enqueued.dup
                                   coordinator.viewers_changed(who)
                                 })
      coordinator = Lich::WebUI::ModalCoordinator.new(
        registry: registry, runtime: host, viewers_present: host.method(:viewers_present?), pages_changed: -> {}
      )
      allow(dispatcher).to receive(:enqueue).and_wrap_original do |original, **options, &work|
        original.call(**options, &work).tap { enqueued << options[:event] }
      end
      calls = Queue.new
      page = registry.register(Lich::WebUI::Page.new(
        owner: owner, id: 'retained', title: 'Retained', on: { close: ->(_event) { calls << :closed } }
      ) { text(key: 'body', content: 'Retained page') })
      address = registry.address_for(page)
      host.handle(first_connection, type: 'attach', page: address)
      viewer = viewers.attachments_for(page).first.viewer_id
      page.observe_monitors(viewer, { source: 'browser', screens: [] })
      host.watch_window(page)
      buttons = [{ id: 'ok', label: 'OK' }]
      aborted = coordinator.open(owner: owner, id: 'abort', title: 'Abort', buttons: buttons, no_viewer: :abort)
      defaulted = coordinator.open(owner: owner, id: 'default', title: 'Default', buttons: buttons,
                                   no_viewer: :default, default_button: 'ok')
      expect(aborted).not_to be_resolved
      expect(defaulted).not_to be_resolved

      host.disconnect(first_connection) unless process_first
      expect(host.browser_closed(page)).to eq(:queued)
      host.disconnect(first_connection) if process_first

      expect(calls.pop(timeout: 2)).to eq(:closed)
      expect(registry.address_for(page)).to eq(address)
      expect(host.viewers_present?(owner)).to be(false)
      expect(page.monitor_snapshot(viewer)).to be_nil
      expect(notifications.first).to include(:close) if process_first
      expect(aborted).to be_resolved
      expect(defaulted).to be_resolved
      expect(aborted.await(timeout: 2)).to have_attributes(reason: :no_viewer, button: nil)
      expect(defaulted.await(timeout: 2)).to have_attributes(reason: :no_viewer, button: 'ok')
      notification_count = notifications.length
      expect(host.browser_closed(page)).to be_nil
      expect(notifications.length).to eq(notification_count)
      expect(calls).to be_empty
    ensure
      coordinator&.shutdown
      host&.shutdown
    end
  end

  %i[shutdown overflow].each do |refusal|
    it "cleans up a retired native viewer when close dispatch is refused by #{refusal}" do
      notifications = []
      host = described_class.new(registry: registry, dispatcher: dispatcher, viewers: viewers,
                                 viewers_changed: ->(who) { notifications << who })
      callback = double('close callback')
      expect(callback).not_to receive(:call)
      page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'refused-close', title: 'Close',
                                                     on: { close: callback }) {})
      host.handle(first_connection, type: 'attach', page: registry.address_for(page))
      viewer = viewers.attachments_for(page).first.viewer_id
      page.observe_monitors(viewer, { source: 'browser', screens: [] })
      host.watch_window(page)
      if refusal == :shutdown
        dispatcher.shutdown_owner(owner)
      else
        allow(dispatcher).to receive(:enqueue).and_raise(Lich::WebUI::Dispatcher::OverflowError, 'queue is full')
      end

      expect(host.browser_closed(page)).to be_nil
      expect(page.monitor_snapshot(viewer)).to be_nil
      expect(notifications).to eq([owner])
      host.disconnect(first_connection)
      expect(host.browser_closed(page)).to be_nil
      expect(notifications).to eq([owner])
    ensure
      host&.shutdown
    end
  end

  it 'preserves monitor data and viewer availability when native close cannot identify one viewer' do
    notifications = []
    host = described_class.new(registry: registry, dispatcher: dispatcher, viewers: viewers,
                               viewers_changed: ->(who) { notifications << who })
    calls = Queue.new
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'shared-close', title: 'Close',
                                                   on: { close: ->(_event) { calls << :closed } }) {})
    [first_connection, second_connection].each do |connection|
      host.handle(connection, type: 'attach', page: registry.address_for(page))
    end
    attached = viewers.attachments_for(page)
    attached.each { |viewer| page.observe_monitors(viewer.viewer_id, { source: 'browser', screens: [] }) }
    host.watch_window(page)

    expect(host.browser_closed(page)).to eq(:queued)
    expect(calls.pop(timeout: 2)).to eq(:closed)
    expect(viewers.attachments_for(page)).to match_array(attached)
    attached.each { |viewer| expect(page.monitor_snapshot(viewer.viewer_id)).not_to be_nil }
    expect(notifications).to be_empty
  ensure
    host&.shutdown
  end

  it 'delivers only detach on a viewer detach; the page stays open and close needs the managed window' do
    callbacks = []
    # Execute on enqueue to deterministically expose the real worker race.
    allow(dispatcher).to receive(:enqueue) { |**_, &callback| callback.call }
    page = nil
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'closing', title: 'Closing', on: {
      close: proc { runtime.close_page(page); callbacks << :close },
      detach: proc { callbacks << :detach }
    }) {})
    address, render = attach(first_connection, page)

    expect(runtime.handle(first_connection, type: 'detach', page: address, generation: render['generation'])).to eq(:detached)
    expect(callbacks).to eq(%i[detach])
    expect(registry.size).to eq(1)
    runtime.browser_closed(page)
    expect(callbacks).to eq(%i[detach close])
    expect(registry.size).to eq(0)
  end

  it 'keeps close callback reads available after the managed window closes and disposes them afterwards' do
    queued = []
    allow(dispatcher).to receive(:enqueue) do |**options, &callback|
      queued << Lich::WebUI::WorkItem.new(cleanup: options[:cleanup], &callback)
    end
    observed = []
    page = nil
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'save-close', title: 'Save', on: {
      close: proc { |event| observed << page.get('page:save-close/text_input:name', viewer: event.viewer_id) }
    }) { text_input(key: 'name', value: 'old', on: { change: proc {} }) })
    address, render = attach(first_connection, page)
    runtime.handle(first_connection, type: 'event', page: address, generation: render['generation'],
                                     cid: 'page:save-close/text_input:name', event: 'change', payload: { value: 'edited' })
    runtime.browser_closed(page)
    expect(runtime.viewers_present?(owner)).to be false
    queued.each(&:call)
    expect(observed).to eq(['edited'])
    expect { page.get('page:save-close/text_input:name', viewer: 'connection-one') }.to raise_error(Lich::WebUI::Error)
  end

  it 'disposes a closing snapshot if owner shutdown cancels its callback' do
    entered = Queue.new
    release = Queue.new
    snapshots = []
    allow(viewers).to receive(:closing_snapshot).and_wrap_original do |original, *args, **options|
      original.call(*args, **options).tap { |snapshot| snapshots << snapshot }
    end
    callback = double('close callback')
    expect(callback).not_to receive(:call)
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'cancel-close', title: 'Cancel', on: { close: callback }) do
      text_input(key: 'name', value: 'draft')
    end)
    attach(first_connection, page)
    dispatcher.enqueue(owner: owner, page_id: page.id, viewer_id: 'busy', cid: 'busy', event: :activate, coalescable: false) do
      entered << true
      release.pop(timeout: 2)
    end
    Timeout.timeout(2) { entered.pop }
    runtime.browser_closed(page)
    closing = snapshots.last
    expect(closing.values).not_to be_empty
    shutdown = Thread.new { dispatcher.shutdown_owner(owner) }
    Timeout.timeout(2) { sleep 0.001 until closing.values.empty? }
    release << true
    expect(shutdown.join(2)).to equal(shutdown)
    expect(closing.values).to be_empty
  ensure
    release << true
    shutdown&.join(2)
  end

  it 'does not retain a page when an in-flight render finishes after close' do
    entered = Queue.new
    release = Queue.new
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'retention', title: 'Retention') do
      entered << true
      release.pop(timeout: 2)
      text(content: 'late')
    end)
    worker = Thread.new { runtime.refresh(page) rescue Lich::WebUI::Error }
    Timeout.timeout(2) { entered.pop }
    runtime.close_page(page)
    release << true
    expect(worker.join(2)).to equal(worker)
    expect(runtime.instance_variable_get(:@degradations)).not_to have_key(page)
  ensure
    release << true
    worker&.join(2)
  end

  it 'discards a queued refresh after close without refreshing a replacement page' do
    entered, release = Queue.new, Queue.new
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'close-refresh', title: 'Old') do
      text(content: 'old')
    end)
    allow(runtime).to receive(:log)
    allow(runtime).to receive(:refresh).and_wrap_original do |original, target|
      entered << Thread.current
      release.pop(timeout: 2)
      original.call(target)
    end
    runtime.send(:schedule_refresh, page)
    worker = Timeout.timeout(2) { entered.pop }
    coordinator = runtime.instance_variable_get(:@render_coordinator)
    expect(runtime.close_page(page)).to equal(page)
    replacement = registry.register(Lich::WebUI::Page.new(owner: owner, id: page.id, title: 'New') do
      text(content: 'new')
    end)
    release << true
    expect(worker.join(2)).to equal(worker)
    expect(runtime).not_to have_received(:log)
    expect(replacement.last_render).to be_nil
    expect(coordinator.instance_variable_get(:@refresh_state)).not_to have_key(page)
    allow(runtime).to receive(:refresh).and_call_original
    expect { runtime.refresh(page) }.to raise_error(Lich::WebUI::Error, /not registered/)
    expect { runtime.refresh(replacement) }.not_to raise_error
  ensure
    release << true
    worker&.join(2)
  end

  it 'still reports scheduled refresh failures for a registered page' do
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'live-refresh', title: 'Live') do
      raise Lich::WebUI::Error, 'invalid live render'
    end)
    scheduled = nil
    allow(runtime).to receive(:schedule_render) { |_key, **_options, &work| scheduled = work }
    runtime.send(:schedule_refresh, page)
    expect { scheduled.call }.to raise_error(Lich::WebUI::Error, 'invalid live render')
  end

  it 'sends a coherent frame when a newer render arrives during serialization' do
    number = 0
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'frames', title: 'Frames') do
      number += 1
      button(key: "button-#{number}", label: number.to_s, on: { activate: proc {} })
    end)
    address, = attach(first_connection, page)
    attachment = viewers.fetch(connection_id: first_connection.viewer_id, address: address)
    # Reproduce a delivery between binding selection and tree serialization.
    allow(viewers).to receive(:serialize).and_wrap_original do |original, *args|
      viewers.deliver(attachment, page.render)
      original.call(*args)
    end
    runtime.send(:send_render, first_connection, attachment)
    frame = first_connection.sent.last
    expect(frame['bindings'].keys).to contain_exactly(frame['tree']['cid'], frame['tree']['children'].first['cid'])
  end

  it 'accepts viewer-delivered generations independently and routes callbacks server-side' do
    callbacks = Queue.new
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'actions', title: 'Actions') do
      button(key: 'go', label: 'Go', on: { activate: ->(event) { callbacks << event } })
    end)
    address, first_render = attach(first_connection, page)
    _address, second_render = attach(second_connection, page)
    button_cid = first_render.dig('tree', 'children', 0, 'cid')

    result = runtime.handle(first_connection, {
      type: 'event', page: address, cid: button_cid, event: 'activate',
      generation: first_render['generation'], payload: {},
    })
    callback = callbacks.pop(timeout: 2) || raise('activate callback did not run')

    expect(second_render['generation']).to be > first_render['generation']
    expect(result).to eq(:queued)
    expect(callback.viewer_id).to start_with('attachment-')
    expect(callback.component.cid).to eq(button_cid)
  end

  it 'accepts actions after concurrent refreshes deliver in reverse generation order' do
    callbacks = Queue.new
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'actions', title: 'Actions') do
      button(key: 'save', label: 'Save', on: { activate: ->(_event) { callbacks << :saved } })
    end)
    address, initial = attach(first_connection, page)
    waiting = Queue.new
    release = Queue.new
    allow(viewers).to receive(:deliver).and_wrap_original do |original, attachment, render|
      if render.generation == initial['generation'] + 1
        waiting << true
        release.pop(timeout: 2)
      end
      original.call(attachment, render)
    end
    delayed = Thread.new { runtime.refresh(page) }
    Timeout.timeout(2) { waiting.pop }
    runtime.refresh(page)
    newest = first_connection.sent.last
    release << true
    Timeout.timeout(2) { delayed.value }

    expect(first_connection.sent.last['generation']).to eq(newest['generation'])
    result = runtime.handle(first_connection, type: 'event', page: address,
                            generation: newest['generation'], cid: newest.dig('tree', 'children', 0, 'cid'),
                            event: 'activate', payload: {})
    expect(result).to eq(:queued)
    expect(Timeout.timeout(2) { callbacks.pop }).to eq(:saved)
  ensure
    delayed&.kill&.join(2)
  end

  it 'reports presentation support and records refused requests as declared degradations' do
    allow(Lich::WebUI::NativeHost).to receive(:platform).and_return(nil)
    allow(Lich::WebUI::WindowPresentation).to receive(:support).and_return({})
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'presentation', title: 'Presentation') do
      presentation(always_on_top: true, borderless: true, hidden: true, opacity: 0.8, scrollbars: false)
    end)

    attach(first_connection, page)

    expect(page.presentation_support).to eq(
      always_on_top: false, borderless: false, hidden: false, minimized: false, minimized_revision: false, opacity: true, scrollbars: true
    )
    expect(page.degradations).to contain_exactly(
      { facility: :presentation, property: :always_on_top, reason: :unsupported_by_browser_host },
      { facility: :presentation, property: :borderless, reason: :unsupported_by_browser_host },
      { facility: :presentation, property: :hidden, reason: :unsupported_by_browser_host }
    )
  end

  it 'reports native window support for both declarative and shim presentation requests on macOS' do
    allow(Lich::WebUI::NativeHost).to receive(:platform).and_return(:macos)
    page = registry.register(
      Lich::WebUI::Page.new(owner: owner, id: 'native-host', title: 'Native host',
                            props: { presentation: { always_on_top: true } }) do
        presentation(borderless: true)
      end
    )
    attach(first_connection, page)
    expect(page.presentation_support).to include(always_on_top: true, borderless: true)
    expect(page.degradations).to be_empty
  end

  it 'reports Windows topmost and opacity support while retaining the Chrome borderless limitation' do
    allow(Lich::WebUI::NativeHost).to receive(:platform).and_return(nil)
    allow(Lich::WebUI::WindowPresentation).to receive(:support).and_return(always_on_top: true, opacity: true)
    expect(runtime.presentation_support).to include(always_on_top: true, opacity: true, borderless: false)
  end

  it 'refuses stale and fabricated component events without invoking callbacks', security_id: 'sec-component-id' do
    callbacks = Queue.new
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'actions', title: 'Actions') do
      button(key: 'go', label: 'Go', on: { activate: ->(_event) { callbacks << true } })
    end)
    address, render = attach(first_connection, page)
    button_cid = render.dig('tree', 'children', 0, 'cid')

    stale = runtime.handle(first_connection, {
      type: 'event', page: address, cid: button_cid, event: 'activate',
      generation: render['generation'] + 1, payload: {}, request: 42,
    })
    expect(first_connection.sent.last(2).map { |message| message['type'] }).to eq(%w[refusal render])
    expect(first_connection.sent[-2]).to include('request' => 42, 'event' => 'activate')
    fabricated = runtime.handle(first_connection, {
      type: 'event', page: address, cid: 'page:actions/button:forged', event: 'activate',
      generation: render['generation'], payload: {},
    })

    expect(stale).to eq(:refused)
    expect(fabricated).to eq(:refused)
    expect(callbacks).to be_empty
    expect(first_connection.sent.map { |message| message['reason'] }).to include('stale_generation', 'component_id')
  end

  describe 'viewer values when an unkeyed sibling moves a control to another ID' do
    let(:state) { { status: false, boxes: %w[A B], field: true } }
    let(:page) do
      shown = state
      registry.register(Lich::WebUI::Page.new(owner: owner, id: 'values', title: 'Values') do
        text(content: 'Saved') if shown[:status]
        shown[:boxes].each { |label| checkbox(label: label, checked: false, on: { change: ->(_event) {} }) }
        text_input(label: 'Name', value: '', on: { change: ->(_event) {} }) if shown[:field]
      end)
    end

    def drain
      finished = Queue.new
      runtime.dispatch(owner: owner) { finished << true }
      expect(finished.pop(timeout: 2)).to be(true)
    end

    def change(address, render, cid, value, request)
      result = runtime.handle(first_connection, type: 'event', page: address, generation: render['generation'], cid: cid,
                                                event: 'change', payload: { value: value }, request: request)
      expect(result).to eq(:queued)
      drain
    end

    # The newest delivered tree's components by label, with their delivered props.
    def shown
      tree = first_connection.sent.reverse.find { |message| message['tree'] }.fetch('tree')
      tree.fetch('children').to_h { |child| [child.dig('props', 'label') || child.dig('props', 'content'), child] }
    end

    it "keeps a viewer's tick on its checkbox, not on the one that took its ID" do
      address, render = attach(first_connection, page)
      change(address, render, shown.fetch('B')['cid'], true, 5)
      state[:status] = true
      runtime.refresh(page)

      expect(shown.fetch('A').dig('props', 'checked')).to be(false)
      expect(shown.fetch('B').dig('props', 'checked')).to be(true)
    end

    it 'keeps typed text in its field when the field moves to another ID' do
      address, render = attach(first_connection, page)
      change(address, render, shown.fetch('Name')['cid'], 'Mahtra', 5)
      state[:status] = true
      runtime.refresh(page)

      expect(shown.fetch('Name').dig('props', 'value')).to eq('Mahtra')
    end

    it 'keeps typed text in a keyed field whose label changes, and in a field whose placeholder changes' do
      count = { n: 4 }
      fields = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'search', title: 'Search') do
        text_input(key: 'search', label: "Search #{count[:n]} items", value: '', on: { change: ->(_event) {} })
        text_input(placeholder: "#{count[:n]} left", value: '', on: { change: ->(_event) {} })
      end)
      address, render = attach(first_connection, fields)
      keyed, plain = render.fetch('tree').fetch('children').map { |child| child['cid'] }
      change(address, render, keyed, 'Mahtra', 5)
      change(address, first_connection.sent.reverse.find { |message| message['tree'] }, plain, 'Kvofe', 6)
      count[:n] = 5
      runtime.refresh(fields)

      values = first_connection.sent.reverse.find { |message| message['tree'] }.fetch('tree').fetch('children').map { |child| child.dig('props', 'value') }
      expect(values).to eq(%w[Mahtra Kvofe])
    end

    it 'keeps typed text in a nested form when a status line above it changes' do
      tick = { n: 1 }
      form = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'nested', title: 'Nested') do
        text(content: "Updated #{tick[:n]}")
        stack do
          %w[Arrows Bolts].each { |name| stack { text(content: name); text_input(label: 'Count', value: '', on: { change: ->(_event) {} }) } }
        end
      end)
      address, render = attach(first_connection, form)
      field = form.render.tree.each.find { |node| node.type == :text_input }.cid
      change(address, render, field, '20', 5)
      tick[:n] = 2
      runtime.refresh(form)

      tree = first_connection.sent.reverse.find { |message| message['tree'] }.fetch('tree')
      found = []
      walk = ->(component) { found << component.dig('props', 'value') if component['type'] == 'text_input'; (component['children'] || []).each(&walk) }
      walk.call(tree)
      expect(found).to eq(['20', ''])
    end

    it 'never gives a vanished row its tick back on a different row that appears later' do
      rows = { names: %w[X] }
      list = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'later', title: 'Later') do
        rows[:names].each { |name| stack { text(content: name); checkbox(label: 'On', checked: false, on: { change: ->(_event) {} }) } }
      end)
      address, render = attach(first_connection, list)
      change(address, render, list.render.tree.each.find { |node| node.type == :checkbox }.cid, true, 5)
      rows[:names] = []
      runtime.refresh(list)
      rows[:names] = %w[Y]
      runtime.refresh(list)

      box = first_connection.sent.reverse.find { |message| message['tree'] }.fetch('tree').fetch('children').first.fetch('children').last
      expect(box.dig('props', 'checked')).to be(false)
    end

    it 'gives a vanished control its value back when it reappears, and never to the control that took its ID' do
      address, render = attach(first_connection, page)
      change(address, render, shown.fetch('B')['cid'], true, 5)
      state[:boxes] = %w[A]
      state[:status] = true
      runtime.refresh(page)
      expect(shown.fetch('A').dig('props', 'checked')).to be(false)

      # B comes back where it was, after A and with nothing new above them.
      state[:boxes] = %w[A B]
      state[:status] = false
      runtime.refresh(page)
      expect(shown.fetch('A').dig('props', 'checked')).to be(false)
      expect(shown.fetch('B').dig('props', 'checked')).to be(true)
    end

    it 'seeds the declared value when a vanished control comes back somewhere else' do
      address, render = attach(first_connection, page)
      change(address, render, shown.fetch('B')['cid'], true, 5)
      state[:boxes] = %w[A]
      runtime.refresh(page)
      # Back with a status line above it: not the place it left, so not its tick.
      state[:boxes] = %w[A B]
      state[:status] = true
      runtime.refresh(page)
      expect(shown.fetch('B').dig('props', 'checked')).to be(false)
    end

    it 'never lets a value set aside at a place overwrite the control that followed into it' do
      address, render = attach(first_connection, page)
      change(address, render, shown.fetch('B')['cid'], true, 5)
      state[:boxes] = %w[A]
      runtime.refresh(page)
      # B comes back below a status line, so unticked, and then moves up into
      # the place its tick was set aside at: the tick it shows now stays.
      state[:boxes] = %w[A B]
      state[:status] = true
      runtime.refresh(page)
      state[:status] = false
      runtime.refresh(page)
      expect(shown.fetch('B').dig('props', 'checked')).to be(false)
    end

    it 'gives a hidden field its typed text back when a line after it in its section changed meanwhile' do
      state = { shown: true, synced: '10:01' }
      form = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'synced', title: 'Synced') do
        stack do
          text(content: 'Notes')
          text_input(label: 'Note', value: '', on: { change: ->(_event) {} }) if state[:shown]
          text(content: "Last synced #{state[:synced]}")
        end
      end)
      address, render = attach(first_connection, form)
      change(address, render, form.render.tree.each.find { |node| node.type == :text_input }.cid, 'half done', 5)
      state[:shown] = false
      runtime.refresh(form)
      state[:synced] = '10:02'
      state[:shown] = true
      runtime.refresh(form)

      field = form.render.tree.each.find { |node| node.type == :text_input }
      expect(viewers.property(viewers.attachments_for(form).first, field, :value)).to eq('half done')
    end

    it 'never gives an editor opened for another item the text typed for the first' do
      state = { editing: 'A' }
      notes = { 'A' => 'note for A', 'B' => 'note for B' }
      editor = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'editor', title: 'Editor') do
        text(content: 'Items')
        text_input(label: 'Note', value: notes[state[:editing]], on: { change: ->(_event) {} }) if state[:editing]
      end)
      address, render = attach(first_connection, editor)
      change(address, render, editor.render.tree.each.find { |node| node.type == :text_input }.cid, 'half-typed for A', 5)
      state[:editing] = nil
      runtime.refresh(editor)
      state[:editing] = 'B'
      runtime.refresh(editor)

      field = editor.render.tree.each.find { |node| node.type == :text_input }
      expect(viewers.property(viewers.attachments_for(editor).first, field, :value)).to eq('note for B')
    end

    # The second review of this layer: keyed rows keep their values when the
    # list reorders, a moved unkeyed row's value never goes to the row that
    # took its place, and a parked value never crosses into another key.
    def picks_page(id, state, keyed:)
      registry.register(Lich::WebUI::Page.new(owner: owner, id: id, title: id) do
        state[:names].each { |name| stack(key: (name if keyed)) { text(content: name); checkbox(label: 'Pick', checked: false, on: { change: ->(_event) {} }) } }
      end)
    end

    def pick_of(page, name) = page.render.tree.children.find { |row| row.children.first.props[:content] == name }.children.last
    def ticked?(page, name) = viewers.property(viewers.attachments_for(page).first, pick_of(page, name), :checked)

    { 'swap' => [%w[a b], %w[b a]], 'rotation' => [%w[a b c], %w[b c a]] }.each do |change, (from, to)|
      it "keeps an unsent tick on a keyed row across a #{change} of the list" do
        state = { names: from }
        picks = picks_page("picks-#{change}", state, keyed: true)
        address, render = attach(first_connection, picks)
        change(address, render, pick_of(picks, 'a').cid, true, 5)
        state[:names] = to
        runtime.refresh(picks)
        expect(ticked?(picks, 'a')).to be(true)
        expect(to.reject { |name| name == 'a' }.map { |name| ticked?(picks, name) }).to all(be(false))
      end
    end

    it "never gives a moved unkeyed row's tick to the row that took its old place" do
      state = { names: %w[A B C] }
      picks = picks_page('picks-moved', state, keyed: false)
      address, render = attach(first_connection, picks)
      change(address, render, pick_of(picks, 'A').cid, true, 5)
      state[:names] = %w[X B C A]
      runtime.refresh(picks)
      expect(ticked?(picks, 'X')).to be(false)
    end

    it "never gives a keyed panel's parked tick to a panel with another key" do
      state = { current: 'A' }
      panel = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'panel', title: 'Panel') do
        text(content: 'Details')
        stack(key: state[:current]) { checkbox(label: 'Confirm', checked: false, on: { change: ->(_event) {} }) } if state[:current]
      end)
      address, render = attach(first_connection, panel)
      change(address, render, panel.render.tree.each.find { |node| node.type == :checkbox }.cid, true, 5)
      state[:current] = nil
      runtime.refresh(panel)
      state[:current] = 'B'
      runtime.refresh(panel)
      box = panel.render.tree.each.find { |node| node.type == :checkbox }
      expect(viewers.property(viewers.attachments_for(panel).first, box, :checked)).to be(false)
      # Panel A back with its own key: its own tick returns.
      state[:current] = nil
      runtime.refresh(panel)
      state[:current] = 'A'
      runtime.refresh(panel)
      box = panel.render.tree.each.find { |node| node.type == :checkbox }
      expect(viewers.property(viewers.attachments_for(panel).first, box, :checked)).to be(true)
    end

    it 'keeps typed text when a banner appears above its form while a line in the form changes' do
      state = { banner: false, count: 1 }
      form = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'banner', title: 'Banner') do
        text(content: 'Banner') if state[:banner]
        stack do
          text(content: "Updated #{state[:count]}")
          text_input(label: 'Name', value: '', on: { change: ->(_event) {} })
        end
      end)
      address, render = attach(first_connection, form)
      change(address, render, form.render.tree.each.find { |node| node.type == :text_input }.cid, 'typed', 5)
      state[:banner] = true
      state[:count] = 2
      runtime.refresh(form)
      field = form.render.tree.each.find { |node| node.type == :text_input }
      expect(viewers.property(viewers.attachments_for(form).first, field, :value)).to eq('typed')
    end

    it 'keeps a collapsed row collapsed when a hidden table is shown again' do
      state = { shown: true }
      tree = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'rows', title: 'Rows') do
        text(content: 'Inventory')
        if state[:shown]
          table(columns: [{ key: 'name', label: 'Name' }], expanded: ['a'], on: { row_toggle: ->(_event) {} },
                rows: [{ key: 'a', cells: { name: 'A' } }, { key: 'a1', parent: 'a', cells: { name: 'A1' } }, { key: 'b', cells: { name: 'B' } }])
        end
      end)
      address, render = attach(first_connection, tree)
      table = tree.render.tree.each.find { |node| node.type == :table }
      runtime.handle(first_connection, type: 'event', page: address, generation: render['generation'], cid: table.cid,
                                       event: 'row_toggle', payload: { row: 'a', expanded: false }, request: 5)
      drain
      state[:shown] = false
      runtime.refresh(tree)
      state[:shown] = true
      runtime.refresh(tree)
      table = tree.render.tree.each.find { |node| node.type == :table }
      expect(viewers.property(viewers.attachments_for(tree).first, table, :expanded)).to eq([])
    end

    it "parks every property of a vanished table, not only the last, and gives them back when it is shown again" do
      shown_table = { on: true }
      inventory = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'inventory', title: 'Inventory') do
        text(content: 'Inventory')
        if shown_table[:on]
          table(columns: [{ key: 'name', label: 'Name' }], rows: [{ key: 'a', cells: { name: 'A' } }, { key: 'b', cells: { name: 'B' } }],
                selection: :single, on: { selection_change: ->(_event) {}, cursor_change: ->(_event) {} })
        end
      end)
      address, render = attach(first_connection, inventory)
      table = render.fetch('tree').fetch('children').last['cid']
      runtime.handle(first_connection, type: 'event', page: address, generation: render['generation'], cid: table,
                                       event: 'selection_change', payload: { rows: ['b'] }, request: 5)
      drain
      latest = first_connection.sent.reverse.find { |message| message['tree'] }
      runtime.handle(first_connection, type: 'event', page: address, generation: latest['generation'], cid: table,
                                       event: 'cursor_change', payload: { row: 'b' }, request: 6)
      drain
      shown_table[:on] = false
      runtime.refresh(inventory)
      shown_table[:on] = true
      runtime.refresh(inventory)

      props = first_connection.sent.reverse.find { |message| message['tree'] }.fetch('tree').fetch('children').last['props']
      expect(props['selected']).to eq(['b'])
      expect(props['cursor']).to include('row' => 'b')
    end

    it 'keeps a tick on one of two checkboxes that look the same while nothing around them changes' do
      state[:boxes] = %w[On On]
      state[:field] = false
      address, render = attach(first_connection, page)
      change(address, render, render.fetch('tree').fetch('children').last['cid'], true, 5)
      runtime.refresh(page)

      checked = first_connection.sent.reverse.find { |message| message['tree'] }.fetch('tree').fetch('children').map { |child| child.dig('props', 'checked') }
      expect(checked).to eq([false, true])
    end

    it 'keeps a tick on the second of two checkboxes that look the same when a status line appears above both' do
      state[:boxes] = %w[On On]
      state[:field] = false
      address, render = attach(first_connection, page)
      boxes = render.fetch('tree').fetch('children')
      change(address, render, boxes.last['cid'], true, 5)
      state[:status] = true
      runtime.refresh(page)

      checked = first_connection.sent.reverse.find { |message| message['tree'] }.fetch('tree').fetch('children')
                                .select { |child| child['type'] == 'checkbox' }.map { |child| child.dig('props', 'checked') }
      expect(checked).to eq([false, true])
    end

    it 'drops a tick on one of two checkboxes that look the same once one of them is gone, since it could land on the other' do
      state[:boxes] = %w[On On]
      state[:field] = false
      address, render = attach(first_connection, page)
      boxes = render.fetch('tree').fetch('children')
      change(address, render, boxes.first['cid'], true, 5)
      state[:boxes] = %w[On]
      runtime.refresh(page)
      runtime.refresh(page)

      checked = first_connection.sent.reverse.find { |message| message['tree'] }.fetch('tree').fetch('children').map { |child| child.dig('props', 'checked') }
      expect(checked).to eq([false])
    end

    # The second review's cases: values follow their control only where the
    # trees align, so a tick never moves to another row's control.
    {
      'flat'     => ->(name, box) { text(content: name); box&.call },
      'in a row' => ->(name, box) { stack { text(content: name); box&.call } }
    }.each do |layout, row|
      it "keeps an unsent tick off the next row's checkbox when the selection moves (#{layout})" do
        selection = { names: %w[A B], selected: 'A' }
        rows = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'favourites', title: 'Favourites') do
          selection[:names].each do |name|
            box = -> { checkbox(label: 'Favourite', checked: false, on: { change: ->(_event) {} }) } if selection[:selected] == name
            instance_exec(name, box, &row)
          end
        end)
        address, render = attach(first_connection, rows)
        change(address, render, rows.render.tree.each.find { |node| node.type == :checkbox }.cid, true, 5)
        selection[:selected] = 'B'
        runtime.refresh(rows)
        runtime.refresh(rows)

        expect(rows.render.tree.each.find { |node| node.type == :checkbox }.then { |box| viewers.property(viewers.attachments_for(rows).first, box, :checked) }).to be(false)
        latest = first_connection.sent.reverse.find { |message| message['tree'] }.fetch('tree')
        found = []
        walk = ->(component) { found << component.dig('props', 'checked') if component['type'] == 'checkbox'; (component['children'] || []).each(&walk) }
        walk.call(latest)
        expect(found).to eq([false])
      end
    end

    it 'never gives a vanished nested row its tick back on a different row that appears later' do
      rows = { names: %w[X], status: false }
      list = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'deeper', title: 'Deeper') do
        text(content: 'Status') if rows[:status]
        rows[:names].each { |name| stack { text(content: name); stack { checkbox(label: 'On', checked: false, on: { change: ->(_event) {} }) } } }
      end)
      address, render = attach(first_connection, list)
      change(address, render, list.render.tree.each.find { |node| node.type == :checkbox }.cid, true, 5)
      rows[:names] = []
      runtime.refresh(list)
      rows[:names] = %w[Y]
      rows[:status] = true
      runtime.refresh(list)

      box = list.render.tree.each.find { |node| node.type == :checkbox }
      expect(viewers.property(viewers.attachments_for(list).first, box, :checked)).to be(false)
    end
  end

  describe 'stale toggles and plain button presses' do
    let(:seen) { Queue.new }
    let(:page) do
      events = seen
      registry.register(Lich::WebUI::Page.new(owner: owner, id: 'order', title: 'Order') do
        checkbox(key: 'echo', label: 'Echo', checked: true, on: { change: ->(event) { events << [:echo, event.payload[:value]] } })
        button(key: 'close', label: 'Close', on: { activate: ->(_event) { events << [:close] } })
        input = text_input(key: 'name', value: '')
        button(key: 'save', label: 'Save', submit: [input], on: { activate: ->(_event) { events << [:save] } })
      end)
    end

    def drain
      finished = Queue.new
      runtime.dispatch(owner: owner) { finished << true }
      expect(finished.pop(timeout: 2)).to be(true)
    end

    def taken
      events = []
      events << seen.pop until seen.empty?
      events
    end

    # Attaches, then advances the page a generation, as a render that crossed
    # the browser's event in flight does. Returns the address, the generation the
    # browser still shows, and the components by key.
    def attach_and_advance
      address, render = attach(first_connection, page)
      runtime.refresh(page)
      echo, close, _name, save = render.fetch('tree').fetch('children')
      [address, render['generation'], { echo: echo['cid'], close: close['cid'], save: save['cid'] }]
    end

    def event(address, generation, cid, name, payload, request)
      runtime.handle(first_connection, type: 'event', page: address, generation: generation, cid: cid,
                                       event: name, payload: payload, request: request)
    end

    it 'applies a stale checkbox change to the current page and keeps it ahead of the next action' do
      address, old, cids = attach_and_advance
      current = first_connection.sent.last['generation']

      # The go2 case: the change went out against the old tree, Close against the new one.
      expect(event(address, old, cids[:echo], 'change', { value: false }, 5)).to eq(:queued)
      expect(event(address, current, cids[:close], 'activate', {}, 6)).to eq(:queued)
      drain

      expect(taken).to eq([[:echo, false], [:close]])
      expect(first_connection.sent.map { |message| message['type'] }).not_to include('refusal')
    end

    it 'applies a stale press of a button that submits nothing' do
      address, old, cids = attach_and_advance
      expect(event(address, old, cids[:close], 'activate', {}, 5)).to eq(:queued)
      drain
      expect(taken).to eq([[:close]])
    end

    it 'still refuses a stale press of a button whose submission depends on the tree it was sent against' do
      address, old, cids = attach_and_advance
      runtime.handle(first_connection, type: 'event', page: address, generation: old, cid: cids[:save],
                                       event: 'activate', payload: {}, submission: [''], request: 5)
      drain
      expect(taken).to be_empty
      expect(first_connection.sent.reverse.find { |message| message['type'] == 'refusal' }).to include('reason' => 'stale_generation')
    end

    it 'still refuses a stale change to a control the current page no longer has' do
      address, old, = attach_and_advance
      expect(event(address, old, 'page:order/checkbox:gone', 'change', { value: false }, 5)).to eq(:refused)
      expect(first_connection.sent.reverse.find { |message| message['type'] == 'refusal' }).to include('reason' => 'stale_generation')
    end

    it 'still refuses a generation the page has not delivered' do
      address, _old, cids = attach_and_advance
      current = first_connection.sent.last['generation']
      expect(event(address, current + 1, cids[:echo], 'change', { value: false }, 5)).to eq(:refused)
      drain
      expect(taken).to be_empty
    end

    context 'when the stale ID may now name a different control' do
      # Unkeyed components take positional IDs. A status line that appears above
      # two buttons moves the second button's old ID to the first.
      let(:shown) { { status: false, labels: %w[Delete Save] } }
      let(:page) do
        events = seen
        state = shown
        registry.register(Lich::WebUI::Page.new(owner: owner, id: 'shift', title: 'Shift') do
          text(content: 'Saved') if state[:status]
          state[:labels].each_with_index do |label, index|
            button(label: label, on: { activate: ->(_event) { events << [label, index] } })
          end
        end)
      end

      # Attaches, then refreshes with or without the status line. Returns the
      # address, the generation the browser still shows, and the second button's ID.
      def attach_and_shift(status:)
        address, render = attach(first_connection, page)
        second = render.fetch('tree').fetch('children').last
        shown[:status] = status
        runtime.refresh(page)
        [address, render['generation'], second['cid']]
      end

      # Registers a page of rows built by +row+ for each name in +names+, whose
      # Remove buttons record the row they belong to.
      def rows_page(id, names, &row)
        events = seen
        registry.register(Lich::WebUI::Page.new(owner: owner, id: id, title: id) do
          names.each { |name| instance_exec(name, ->(_event) { events << [:remove, name] }, &row) }
        end)
      end

      it 'applies a stale press to the button the user pressed, not the one that took its ID' do
        address, old, save = attach_and_shift(status: true)
        expect(page.render.tree.find(save).props[:label]).to eq('Delete')

        expect(event(address, old, save, 'activate', {}, 5)).to eq(:queued)
        drain
        expect(taken).to eq([['Save', 1]])
      end

      it 'follows the second of two look-alike buttons past a status line inserted above both' do
        shown[:labels] = %w[Remove Remove]
        address, old, second = attach_and_shift(status: true)
        expect(event(address, old, second, 'activate', {}, 5)).to eq(:queued)
        drain
        expect(taken).to eq([['Remove', 1]])
      end

      it 'refuses a stale press on one of two look-alike buttons once one of them is gone' do
        shown[:labels] = %w[Remove Remove]
        address, old, second = attach_and_shift(status: false)
        shown[:labels] = %w[Remove]
        runtime.refresh(page)
        expect(event(address, old, second, 'activate', {}, 5)).to eq(:refused)
        drain
        expect(taken).to be_empty
        expect(first_connection.sent.reverse.find { |message| message['type'] == 'refusal' }).to include('reason' => 'stale_generation')
      end

      it 'still applies a stale press when the unkeyed button kept its place' do
        address, old, save = attach_and_shift(status: false)
        expect(event(address, old, save, 'activate', {}, 5)).to eq(:queued)
        drain
        expect(taken).to eq([['Save', 1]])
      end

      it 'applies a stale press when only an earlier button was relabelled' do
        address, old, save = attach_and_shift(status: false)
        shown[:labels] = %w[Undo Save]
        runtime.refresh(page)
        expect(event(address, old, save, 'activate', {}, 5)).to eq(:queued)
        drain
        expect(taken).to eq([['Save', 1]])
      end

      it 'refuses a stale press on a keyed button relabelled since, as Start becoming Stop' do
        pressed = seen
        state = { running: false }
        toggled = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'run', title: 'Run') do
          button(key: 'run', label: state[:running] ? 'Stop' : 'Start', on: { activate: ->(_event) { pressed << [:run, state[:running]] } })
        end)
        address, render = attach(first_connection, toggled)
        state[:running] = true
        runtime.refresh(toggled)

        cid = render.fetch('tree').fetch('children').first['cid']
        expect(event(address, render['generation'], cid, 'activate', {}, 5)).to eq(:refused)
        drain
        expect(taken).to be_empty
      end

      it 'refuses a stale press older than the generations it keeps identities for' do
        address, render = attach(first_connection, page)
        save = render.fetch('tree').fetch('children').last
        Lich::WebUI::ViewerStore::REPLAY_IDENTITY_GENERATIONS.times { runtime.refresh(page) }
        expect(event(address, render['generation'], save['cid'], 'activate', {}, 5)).to eq(:refused)
        drain
        expect(taken).to be_empty
      end

      # The review's case: removing the clicked row itself slid the next row's
      # identical Remove into its ID. A double press does it: the first press
      # removes the row, the second goes out against the old tree.
      {
        'a text and a Remove per row'       => lambda { |name, remove|
          text(content: name)
          button(label: 'Remove', on: { activate: remove })
        },
        'a bare Remove per row'             => ->(_name, remove) { button(label: 'Remove', on: { activate: remove }) },
        'a row holding a text and a Remove' => ->(name, remove) { stack { text(content: name); button(label: 'Remove', on: { activate: remove }) } }
      }.each do |layout, row|
        it "refuses a stale press on a removed row instead of pressing the next row's Remove (#{layout})" do
          names = %w[A B]
          shown_rows = rows_page('rows', names, &row)
          address, render = attach(first_connection, shown_rows)
          tree = shown_rows.render.tree
          a_remove = tree.each.find { |node| node.type == :button }.cid
          names.shift
          runtime.refresh(shown_rows)
          expect(shown_rows.render.tree.find(a_remove)&.props&.fetch(:label)).to eq('Remove')

          expect(event(address, render['generation'], a_remove, 'activate', {}, 5)).to eq(:refused)
          drain
          expect(taken).to be_empty
        end
      end

      it 'follows a stale press into its row when rows with different text keep their order' do
        names = %w[A B]
        shown_rows = rows_page('rows', names) { |name, remove| stack { text(content: name); button(label: 'Remove', on: { activate: remove }) } }
        address, render = attach(first_connection, shown_rows)
        b_remove = shown_rows.render.tree.each.select { |node| node.type == :button }.last.cid
        names.unshift('Z')
        runtime.refresh(shown_rows)

        expect(event(address, render['generation'], b_remove, 'activate', {}, 5)).to eq(:queued)
        drain
        expect(taken).to eq([[:remove, 'B']])
      end

      it 'applies a stale press in rows that look the same when nothing around it changed' do
        pressed = seen
        rows = { count: 2 }
        shown_rows = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'ropes', title: 'Ropes') do
          rows[:count].times { |index| stack { text(content: 'rope'); button(label: 'Remove', on: { activate: ->(_event) { pressed << [:remove, index] } }) } }
        end)
        address, render = attach(first_connection, shown_rows)
        first = shown_rows.render.tree.each.find { |node| node.type == :button }.cid
        runtime.refresh(shown_rows)

        expect(event(address, render['generation'], first, 'activate', {}, 5)).to eq(:queued)
        drain
        expect(taken).to eq([[:remove, 0]])
      end

      it 'refuses a stale press on the first of two bare Remove buttons once the first is gone' do
        pressed = seen
        rows = { names: %w[A B] }
        shown_rows = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'bare', title: 'Bare') do
          rows[:names].each { |name| button(label: 'Remove', on: { activate: ->(_event) { pressed << [:remove, name] } }) }
        end)
        address, render = attach(first_connection, shown_rows)
        first = render.fetch('tree').fetch('children').first['cid']
        rows[:names] = %w[B]
        runtime.refresh(shown_rows)

        expect(event(address, render['generation'], first, 'activate', {}, 5)).to eq(:refused)
        drain
        expect(taken).to be_empty
      end

      # The second review's case: a Delete shown only on the selected row is
      # the only Delete on the page in every render, so it says nothing about
      # its row. Neither a moved selection nor a double press may run it on
      # another row.
      {
        'flat'     => ->(name, delete) { text(content: name); delete&.call },
        'in a row' => ->(name, delete) { stack { text(content: name); delete&.call } }
      }.each do |layout, row|
        {
          'the selection moves to the next row'                 => [%w[A B C], 'B'],
          'a double press deletes the row and selects the next' => [%w[B C], 'B']
        }.each do |change, (later_names, later_selected)|
          it "refuses a stale press on a Delete shown on the selected row only when #{change} (#{layout})" do
            pressed = seen
            state = { names: %w[A B C], selected: 'A' }
            rows = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'selected', title: 'Selected') do
              state[:names].each do |name|
                delete = -> { button(label: 'Delete', on: { activate: ->(_event) { pressed << [:delete, name] } }) } if state[:selected] == name
                instance_exec(name, delete, &row)
              end
            end)
            address, render = attach(first_connection, rows)
            delete = rows.render.tree.each.find { |node| node.type == :button }.cid
            state[:names], state[:selected] = later_names, later_selected
            runtime.refresh(rows)

            expect(event(address, render['generation'], delete, 'activate', {}, 5)).to eq(:refused)
            drain
            expect(taken).to be_empty
          end
        end
      end

      # The quick second press: Delete on A, then on B before the redraw that
      # removed A arrives. B's row tells itself apart, keyed or not.
      [false, true].each do |keyed|
        it "applies a quick second press in a list after the first press removed the row before it (#{keyed ? 'keyed' : 'unkeyed'} rows)" do
          pressed = seen
          state = { names: %w[A B C] }
          rows = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'quick', title: 'Quick') do
            state[:names].each do |name|
              stack(key: (name if keyed)) do
                text(content: name)
                button(label: 'Delete', on: { activate: ->(_event) { pressed << [:delete, name]; state[:names] -= [name] } })
              end
            end
          end)
          address, render = attach(first_connection, rows)
          a_delete, b_delete = rows.render.tree.each.select { |node| node.type == :button }.map(&:cid)
          expect(event(address, render['generation'], a_delete, 'activate', {}, 5)).to eq(:queued)
          drain
          runtime.refresh(rows)

          expect(event(address, render['generation'], b_delete, 'activate', {}, 6)).to eq(:queued)
          drain
          expect(taken).to eq([[:delete, 'A'], [:delete, 'B']])
        end
      end

      # The third review's cases. A keyed list that reorders keeps its stale
      # clicks on their own row; an unkeyed row that moved is refused rather
      # than run on the row that took its old place.
      { 'swap' => [%w[a b], %w[b a]], 'rotation' => [%w[a b c], %w[b c a]] }.each do |change, (from, to)|
        it "applies a stale press on a keyed row after a #{change} of the list" do
          pressed = seen
          state = { names: from }
          rows = registry.register(Lich::WebUI::Page.new(owner: owner, id: "keyed-#{change}", title: 'Keyed') do
            state[:names].each { |name| stack(key: name) { text(content: name); button(label: 'Delete', on: { activate: ->(_event) { pressed << [:delete, name] } }) } }
          end)
          address, render = attach(first_connection, rows)
          a_delete = rows.render.tree.children.first.children.last.cid
          state[:names] = to
          runtime.refresh(rows)

          expect(event(address, render['generation'], a_delete, 'activate', {}, 5)).to eq(:queued)
          drain
          expect(taken).to eq([[:delete, 'a']])
        end
      end

      it 'refuses a stale press on an unkeyed row that moved, instead of running it on the row that took its place' do
        pressed = seen
        state = { names: %w[A B C] }
        rows = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'moved', title: 'Moved') do
          state[:names].each { |name| stack { text(content: name); button(label: 'Delete', on: { activate: ->(_event) { pressed << [:delete, name] } }) } }
        end)
        address, render = attach(first_connection, rows)
        a_delete = rows.render.tree.children.first.children.last.cid
        state[:names] = %w[X B C A]
        runtime.refresh(rows)

        expect(event(address, render['generation'], a_delete, 'activate', {}, 5)).to eq(:refused)
        drain
        expect(taken).to be_empty
      end

      # The fourth review's case: a row's content changing in the same render
      # that inserts a status line looks like a row replaced, so a stale click
      # is refused rather than run on the replacement.
      { 'a row of two' => [%w[A B], %w[X B]], 'a single panel' => [%w[A], %w[X]] }.each do |shape, (from, to)|
        it "refuses a stale press when #{shape} is replaced while a status line appears" do
          pressed = seen
          state = { names: from, saved: false }
          rows = registry.register(Lich::WebUI::Page.new(owner: owner, id: "replaced-#{from.length}", title: 'Replaced') do
            text(content: 'Saved') if state[:saved]
            state[:names].each { |name| stack { text(content: name); button(label: 'Delete', on: { activate: ->(_event) { pressed << [:delete, name] } }) } }
          end)
          address, render = attach(first_connection, rows)
          a_delete = rows.render.tree.children.first.children.last.cid
          state[:names] = to
          state[:saved] = true
          runtime.refresh(rows)

          expect(event(address, render['generation'], a_delete, 'activate', {}, 5)).to eq(:refused)
          drain
          expect(taken).to be_empty
        end
      end

      it 'applies a stale press when a status line after the button is removed' do
        pressed = seen
        state = { saved: true }
        form = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'saved', title: 'Saved') do
          button(label: 'Save', on: { activate: ->(_event) { pressed << [:save] } })
          text(content: 'Saved.') if state[:saved]
        end)
        address, render = attach(first_connection, form)
        save = render.fetch('tree').fetch('children').first['cid']
        state[:saved] = false
        runtime.refresh(form)

        expect(event(address, render['generation'], save, 'activate', {}, 5)).to eq(:queued)
        drain
        expect(taken).to eq([[:save]])
      end

      it 'applies a stale press when a disabled look-alike is appended after the button' do
        pressed = seen
        state = { second: false }
        profile = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'profile', title: 'Profile') do
          text(content: 'Profile')
          button(label: 'Save', on: { activate: ->(_event) { pressed << [:save, 1] } })
          button(label: 'Save', disabled: true, on: { activate: ->(_event) { pressed << [:save, 2] } }) if state[:second]
        end)
        address, render = attach(first_connection, profile)
        save = render.fetch('tree').fetch('children').last['cid']
        state[:second] = true
        runtime.refresh(profile)

        expect(event(address, render['generation'], save, 'activate', {}, 5)).to eq(:queued)
        drain
        expect(taken).to eq([[:save, 1]])
      end

      it 'refuses a stale press when a checkbox-then-label list loses its first row and gains another' do
        pressed = seen
        rows = { names: %w[A B] }
        shown_rows = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'after', title: 'After') do
          rows[:names].each do |name|
            button(label: 'Remove', on: { activate: ->(_event) { pressed << [:remove, name] } })
            text(content: name)
          end
        end)
        address, render = attach(first_connection, shown_rows)
        first = render.fetch('tree').fetch('children').first['cid']
        rows[:names] = %w[B C]
        runtime.refresh(shown_rows)

        expect(event(address, render['generation'], first, 'activate', {}, 5)).to eq(:refused)
        drain
        expect(taken).to be_empty
      end
    end

    it 'checks a stale change against the current page, so a control disabled since is refused' do
      address, render = attach(first_connection, page)
      echo = render.fetch('tree').fetch('children').first
      page.set(echo['cid'], :disabled, true)
      drain
      runtime.refresh(page)
      expect(event(address, render['generation'], echo['cid'], 'change', { value: false }, 5)).to eq(:refused)
      drain
      expect(taken).to be_empty
    end
  end

  # The shim-models Chrome case (#2609): a cell edit, a selection and a choice
  # sent against a tree a render replaced in flight, then Read models pressed
  # against the new tree.
  describe 'stale table events and choices' do
    let(:seen) { Queue.new }
    let(:rows) { %w[a b] }
    let(:editable) { false }
    let(:page) do
      events = seen
      names = rows
      free_text = editable
      store = viewers
      page = nil
      page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'models', title: 'Models') do
        table(key: 'models', columns: [{ key: 'name', label: 'Name' }, { key: 'on', label: 'On', editor: { type: 'checkbox' } }],
              rows: [{ key: 'parent', cells: { name: 'Parent', on: false } }] +
                    names.map { |name| { key: name, parent: 'parent', cells: { name: name.upcase, on: false } } },
              selection: :multi,
              on: { selection_change: ->(event) { events << [:select, event.payload[:rows]] },
                    cursor_change: ->(event) { events << [:cursor, event.payload[:row]] },
                    cell_edit: ->(event) { events << [:edit, event.payload[:row], event.payload[:value]] },
                    row_activate: ->(event) { events << [:activate, event.payload[:row]] },
                    row_toggle: ->(event) { events << [:toggle, event.payload[:row], event.payload[:expanded]] } })
        select(key: 'choice', options: [{ value: 'first', label: 'Duplicate' }, { value: 'second', label: 'Duplicate' }], value: 'first',
               editable: free_text, on: { change: ->(event) { events << [:choice, event.payload[:value]] } })
        # Reads what the server holds when Read runs, as the models script does.
        button(key: 'read', label: 'Read models', on: { activate: lambda { |event|
          table, choice = page.last_render.tree.children
          viewer = store.attachment_for_viewer(page, event.viewer_id)
          events << [:read, store.property(viewer, table, :selected), store.property(viewer, choice, :value)]
        } })
      end)
    end

    def drain
      finished = Queue.new
      runtime.dispatch(owner: owner) { finished << true }
      expect(finished.pop(timeout: 2)).to be(true)
    end

    def taken
      events = []
      events << seen.pop until seen.empty?
      events
    end

    def event(address, generation, cid, name, payload, request)
      runtime.handle(first_connection, type: 'event', page: address, generation: generation, cid: cid,
                                       event: name, payload: payload, request: request)
    end

    # Attaches, then advances the page a generation. Returns the address, the
    # generation the browser still shows and the component IDs by key.
    def attach_and_advance
      address, render = attach(first_connection, page)
      runtime.refresh(page)
      table, choice, read = render.fetch('tree').fetch('children')
      [address, render['generation'], { table: table['cid'], choice: choice['cid'], read: read['cid'] }]
    end

    def refusals = first_connection.sent.select { |message| message['type'] == 'refusal' }

    it 'applies them to the current page and keeps them ahead of the next action' do
      address, old, cids = attach_and_advance
      current = first_connection.sent.last['generation']

      expect(event(address, old, cids[:table], 'row_toggle', { row: 'parent', expanded: true }, 4)).to eq(:queued)
      expect(event(address, old, cids[:table], 'selection_change', { rows: ['b'] }, 5)).to eq(:queued)
      expect(event(address, old, cids[:table], 'cursor_change', { row: 'b', column: 'on' }, 6)).to eq(:queued)
      expect(event(address, old, cids[:table], 'cell_edit', { row: 'b', column: 'on', value: true }, 7)).to eq(:queued)
      expect(event(address, old, cids[:table], 'row_activate', { row: 'b' }, 8)).to eq(:queued)
      expect(event(address, old, cids[:choice], 'change', { value: 'second' }, 9)).to eq(:queued)
      expect(event(address, current, cids[:read], 'activate', {}, 10)).to eq(:queued)
      drain

      expect(taken).to eq([[:toggle, 'parent', true], [:select, ['b']], [:cursor, 'b'], [:edit, 'b', true], [:activate, 'b'],
                           [:choice, 'second'], [:read, ['b'], 'second']])
      expect(refusals).to be_empty
    end

    context 'with an editable choice' do
      let(:editable) { true }

      it 'applies stale typed text in order, ahead of the next action' do
        address, old, cids = attach_and_advance
        current = first_connection.sent.last['generation']
        expect(event(address, old, cids[:choice], 'change', { value: 'Typed' }, 5)).to eq(:queued)
        expect(event(address, current, cids[:read], 'activate', {}, 6)).to eq(:queued)
        drain
        expect(taken).to eq([[:choice, 'Typed'], [:read, [], 'Typed']])
        expect(refusals).to be_empty
      end
    end

    it 'still refuses a stale table event naming a row the current page no longer has' do
      address, render = attach(first_connection, page)
      table = render.fetch('tree').fetch('children').first['cid']
      # The repository script rebuilds its list on every search: the row the
      # user clicked has a new key in the newer tree.
      rows.replace(%w[a c])
      runtime.refresh(page)

      expect(event(address, render['generation'], table, 'selection_change', { rows: ['b'] }, 5)).to eq(:refused)
      expect(event(address, render['generation'], table, 'row_activate', { row: 'b' }, 6)).to eq(:refused)
      expect(event(address, render['generation'], table, 'selection_change', { rows: %w[a b] }, 7)).to eq(:refused)
      drain
      expect(taken).to be_empty
      expect(refusals.map { |message| message['reason'] }).to eq(%w[stale_generation] * 3)
    end

    it 'still refuses a stale choice the current page no longer offers, as the validator would' do
      address, old, cids = attach_and_advance
      expect(event(address, old, cids[:choice], 'change', { value: 'third' }, 5)).to eq(:refused)
      drain
      expect(taken).to be_empty
      expect(refusals.last).to include('reason' => 'contract')
    end

    it 'still refuses a stale table event with a malformed or missing row list as stale' do
      address, old, cids = attach_and_advance
      [{ rows: 'b' }, { rows: [1] }, { row: nil }, {}, nil].each_with_index do |payload, index|
        message = { type: 'event', page: address, generation: old, cid: cids[:table], event: 'selection_change', request: 5 + index }
        message[:payload] = payload unless payload.nil?
        expect(runtime.handle(first_connection, **message)).to eq(:refused)
      end
      drain
      expect(taken).to be_empty
      expect(refusals.map { |message| message['reason'] }).to eq(%w[stale_generation] * 5)
    end
  end

  # The browser holds a table selection, cursor or checkbox cell it has sent
  # until a render names its request in input_requests (#2609, shim-models).
  describe 'table change acknowledgements' do
    def drain
      finished = Queue.new
      runtime.dispatch(owner: owner) { finished << true }
      expect(finished.pop(timeout: 2)).to be(true)
    end

    def table_page(id, on)
      registry.register(Lich::WebUI::Page.new(owner: owner, id: id, title: id) do
        table(key: 'rows', columns: [{ key: 'name', label: 'Name' }, { key: 'on', label: 'On', editor: { type: 'checkbox' } }],
              rows: [{ key: 'a', cells: { name: 'A', on: false } }, { key: 'b', cells: { name: 'B', on: false } }],
              selection: :single, selected: ['a'], on: on)
      end)
    end

    def send_event(address, render, name, payload, request)
      runtime.handle(first_connection, type: 'event', page: address, generation: render['generation'],
                                       cid: render.dig('tree', 'children', 0, 'cid'), event: name, payload: payload, request: request)
    end

    # Holds the owner queue until +gate+ is released, so a render can be taken
    # while the changes queued behind it have not run.
    def block_owner(gate)
      started = Queue.new
      runtime.dispatch(owner: owner) do
        started << true
        gate.pop(timeout: 2)
      end
      expect(started.pop(timeout: 2)).to be(true)
    end

    def latest_requests(page)
      runtime.refresh(page)
      first_connection.sent.reverse.find { |message| message['type'] == 'render' }['input_requests']
    end

    %w[selection_change cursor_change cell_edit].each do |name|
      it "acknowledges a #{name} only once its owner job runs" do
        payloads = { 'selection_change' => { rows: ['b'] }, 'cursor_change' => { row: 'b' },
                     'cell_edit' => { row: 'b', column: 'on', value: true } }
        page = table_page("ack-#{name}", { name.to_sym => proc {} })
        address, render = attach(first_connection, page)
        gate = Queue.new
        block_owner(gate)
        expect(send_event(address, render, name, payloads.fetch(name), 5)).to eq(:queued)
        table = render.dig('tree', 'children', 0, 'cid')
        expect(latest_requests(page)).not_to include(table)
        gate << true
        drain
        expect(latest_requests(page)).to include(table => 5)
      end
    end

    it 'does not let a later cursor change acknowledge a guarded selection still waiting for its job' do
      callback = proc {}
      callback.define_singleton_method(:prepare_selection) { |context| context.payload }
      page = table_page('ack-order', { selection_change: callback, cursor_change: proc {} })
      address, render = attach(first_connection, page)
      table = render.dig('tree', 'children', 0, 'cid')
      gate = Queue.new
      block_owner(gate)
      expect(send_event(address, render, 'selection_change', { rows: ['b'] }, 5)).to eq(:queued)
      expect(send_event(address, render, 'cursor_change', { row: 'b' }, 6)).to eq(:queued)
      waiting = latest_requests(page)
      expect(waiting).not_to include(table)
      gate << true
      drain
      expect(latest_requests(page)).to include(table => 6)
      viewer = viewers.attachments_for(page).first
      expect(viewers.property(viewer, page.last_render.tree.find(table), :selected)).to eq(['b'])
    end

    it 'acknowledges a vetoed guarded selection with the render that restores the server selection' do
      callback = proc {}
      callback.define_singleton_method(:prepare_selection) { |_context| { rows: ['a'] } }
      page = table_page('ack-veto', { selection_change: callback })
      address, render = attach(first_connection, page)
      table = render.dig('tree', 'children', 0, 'cid')
      before = first_connection.sent.count { |message| message['type'] == 'render' }
      expect(send_event(address, render, 'selection_change', { rows: ['b'] }, 5)).to eq(:queued)
      drain
      restoring = nil
      Timeout.timeout(2) do
        sleep 0.005 until (restoring = first_connection.sent.select { |message| message['type'] == 'render' }[before])
      end
      expect(restoring['input_requests']).to include(table => 5)
      expect(restoring.dig('tree', 'children', 0, 'props', 'selected')).to eq(['a'])
    end

    # Renders sent after the first +before+, oldest first, once the block accepts them.
    def renders_after(before)
      Timeout.timeout(2) do
        loop do
          renders = first_connection.sent.select { |message| message['type'] == 'render' }.drop(before)
          return renders if yield(renders)

          sleep 0.005
        end
      end
    end

    %w[selection_change cursor_change].each do |name|
      it "acknowledges a #{name} in a render its own callback sends" do
        payloads = { 'selection_change' => { rows: ['b'] }, 'cursor_change' => { row: 'b' } }
        page = table_page("ack-self-#{name}", { name.to_sym => proc { |context| runtime.refresh(context.page) } })
        address, render = attach(first_connection, page)
        table = render.dig('tree', 'children', 0, 'cid')
        before = first_connection.sent.count { |message| message['type'] == 'render' }
        expect(send_event(address, render, name, payloads.fetch(name), 5)).to eq(:queued)
        drain
        own = renders_after(before) { |renders| renders.any? }.first
        expect(own['input_requests']).to include(table => 5)
      end
    end

    # A native cell_edit callback that changes the value and refreshes the page
    # sends its render before the edit is acknowledged; the browser must still
    # end on the callback's value, not the text the user typed (#2790 review).
    it 'ends on the value a cell_edit callback stored when the callback refreshes the page itself' do
      stored = 'old'
      store_and_refresh = proc do |context|
        stored = context.payload[:value].upcase
        runtime.refresh(context.page)
      end
      edited = Lich::WebUI::Page.new(owner: owner, id: 'ack-cell-refresh', title: 'cells') do
        table(key: 'rows', columns: [{ key: 'name', label: 'Name', editor: { type: 'text' } }],
              rows: [{ key: 'a', cells: { name: stored } }], selection: :single, on: { cell_edit: store_and_refresh })
      end
      registry.register(edited)
      address, render = attach(first_connection, edited)
      table = render.dig('tree', 'children', 0, 'cid')
      before = first_connection.sent.count { |message| message['type'] == 'render' }
      expect(send_event(address, render, 'cell_edit', { row: 'a', column: 'name', value: 'typed' }, 5)).to eq(:queued)
      drain
      cell = ->(message) { message.dig('tree', 'children', 0, 'props', 'rows', 0, 'cells', 'name') }
      renders = renders_after(before) { |sent| sent.any? { |message| (message['input_requests'] || {})[table].to_i >= 5 } }
      acknowledged = renders.find { |message| (message['input_requests'] || {})[table].to_i >= 5 }
      expect(cell.call(acknowledged)).to eq('TYPED')
      expect(cell.call(renders.last)).to eq('TYPED')
    end

    # An unkeyed table whose ID changes when a line is added above it: the
    # acknowledgement must follow the table to its new ID (#2790 review).
    def moving_table_page(id, on, line)
      registry.register(Lich::WebUI::Page.new(owner: owner, id: id, title: id) do
        text(content: 'Status') if line.call
        table(columns: [{ key: 'name', label: 'Name' }, { key: 'on', label: 'On', editor: { type: 'checkbox' } }],
              rows: [{ key: 'a', cells: { name: 'A', on: false } }, { key: 'b', cells: { name: 'B', on: false } }],
              selection: :single, on: on)
      end)
    end

    def table_cid(message)
      message['tree']['children'].find { |child| child['type'] == 'table' }['cid']
    end

    it 'acknowledges a cell_edit at the ID its table has after the callback moved it' do
      line = false
      move_and_refresh = proc do |context|
        line = true
        runtime.refresh(context.page)
      end
      page = moving_table_page('ack-cell-move', { cell_edit: move_and_refresh }, -> { line })
      address, render = attach(first_connection, page)
      before = first_connection.sent.count { |message| message['type'] == 'render' }
      expect(runtime.handle(first_connection, type: 'event', page: address, generation: render['generation'],
                                              cid: table_cid(render), event: 'cell_edit',
                                              payload: { row: 'b', column: 'on', value: true }, request: 5)).to eq(:queued)
      drain
      renders = renders_after(before) { |sent| sent.length >= 2 }
      moved = table_cid(renders.last)
      expect(moved).not_to eq(table_cid(render))
      expect(renders.last['input_requests']).to include(moved => 5)
    end

    it 'acknowledges a cursor_change at the ID its table has when its job runs' do
      line = false
      page = moving_table_page('ack-cursor-move', { cursor_change: proc {} }, -> { line })
      address, render = attach(first_connection, page)
      gate = Queue.new
      block_owner(gate)
      expect(runtime.handle(first_connection, type: 'event', page: address, generation: render['generation'],
                                              cid: table_cid(render), event: 'cursor_change',
                                              payload: { row: 'b' }, request: 5)).to eq(:queued)
      line = true
      runtime.refresh(page)
      gate << true
      drain
      runtime.refresh(page)
      latest = first_connection.sent.reverse.find { |message| message['type'] == 'render' }
      expect(table_cid(latest)).not_to eq(table_cid(render))
      expect(latest['input_requests']).to include(table_cid(latest) => 5)
    end

    context 'when a cell_edit callback refreshes and then terminates its own owner' do
      let(:logged) { Queue.new }
      let(:dispatcher) { Lich::WebUI::Dispatcher.new(logger: proc { |level, message| logged << [level, message] }) }

      it 'logs no callback failure for the follow-up render it no longer needs' do
        refresh_and_quit = proc do |context|
          runtime.refresh(context.page)
          runtime.terminate_owner(owner)
        end
        page = table_page('ack-cell-quit', { cell_edit: refresh_and_quit })
        address, render = attach(first_connection, page)
        expect(send_event(address, render, 'cell_edit', { row: 'b', column: 'on', value: true }, 5)).to eq(:queued)
        Timeout.timeout(2) { sleep 0.005 until first_connection.sent.any? { |message| message['type'] == 'page_closed' } }
        sleep 0.1
        messages = []
        messages << logged.pop until logged.empty?
        expect(messages.select { |level, _message| level == :error }).to be_empty
      end
    end

    it 'sends no extra render after a cell_edit whose callback rendered nothing' do
      page = table_page('ack-cell-quiet', { cell_edit: proc {} })
      address, render = attach(first_connection, page)
      before = first_connection.sent.count { |message| message['type'] == 'render' }
      expect(send_event(address, render, 'cell_edit', { row: 'b', column: 'on', value: true }, 5)).to eq(:queued)
      drain
      sleep 0.1
      expect(first_connection.sent.count { |message| message['type'] == 'render' }).to eq(before)
    end

    it 'acknowledges a change whose callback raised, so the browser stops holding it' do
      page = table_page('ack-raise', { cursor_change: proc { raise 'callback failure' } })
      address, render = attach(first_connection, page)
      expect(send_event(address, render, 'cursor_change', { row: 'b' }, 5)).to eq(:queued)
      drain
      expect(latest_requests(page)).to include(render.dig('tree', 'children', 0, 'cid') => 5)
    end
  end

  describe 'stale-generation refusals' do
    let(:page) do
      # A text change keeps the strict generation check (a toggle or plain
      # button press would be applied against the current tree instead).
      registry.register(Lich::WebUI::Page.new(owner: owner, id: 'stale', title: 'Stale') do
        text_input(key: 'query', value: '', change_mode: :input, on: { change: proc {} })
      end)
    end

    def attach_as(connection, version)
      address = registry.address_for(page)
      runtime.handle(connection, type: 'attach', page: address, version: version)
      [address, connection.sent.last]
    end

    def refuse_stale(connection, address, render)
      runtime.handle(connection, type: 'event', page: address, cid: render.dig('tree', 'children', 0, 'cid'),
                                 event: 'change', generation: render['generation'] - 1, payload: { value: 'x' }, request: 9)
    end

    it 'names the delivered generation and sends no second copy of the page to a 2.54 browser' do
      address, = attach_as(first_connection, '2.54.0')
      runtime.refresh(page)
      render = first_connection.sent.last
      before = first_connection.sent.size

      expect(refuse_stale(first_connection, address, render)).to eq(:refused)
      refusal = { 'type' => 'refusal', 'reason' => 'stale_generation', 'message' => 'Message refused', 'page' => address,
                  'cid' => render.dig('tree', 'children', 0, 'cid'), 'event' => 'change', 'request' => 9,
                  'generation' => render['generation'] }
      expect(first_connection.sent.drop(before)).to eq([refusal])
    end

    it 'still sends the page after the refusal to a browser older than 2.54' do
      address, = attach_as(second_connection, '2.53.0')
      runtime.refresh(page)
      render = second_connection.sent.last
      before = second_connection.sent.size

      refuse_stale(second_connection, address, render)
      refusal, resent = second_connection.sent.drop(before)
      expect(refusal).to include('type' => 'refusal', 'generation' => render['generation'])
      expect(resent).to include('type' => 'render', 'generation' => render['generation'])
    end

    it 'decides per connection, so one old browser does not cost a current one the saving' do
      current_address, = attach_as(first_connection, '2.54.0')
      attach_as(second_connection, '2.53.0')
      runtime.refresh(page)

      refuse_stale(first_connection, current_address, first_connection.sent.last)
      refuse_stale(second_connection, current_address, second_connection.sent.last)
      expect(first_connection.sent.last['type']).to eq('refusal')
      expect(second_connection.sent.last['type']).to eq('render')
    end

    it 'forgets a browser version when its connection goes away' do
      attach_as(first_connection, '2.54.0')
      expect(runtime.instance_variable_get(:@refusal_replays)).to eq('connection-one' => true)
      runtime.disconnect(first_connection)
      expect(runtime.instance_variable_get(:@refusal_replays)).to be_empty
    end

    it 'gives other refusals no generation' do
      address, render = attach_as(first_connection, '2.54.0')
      runtime.handle(first_connection, type: 'event', page: address, cid: 'page:stale/button:forged', event: 'activate',
                                       generation: render['generation'], payload: {})
      expect(first_connection.sent.last).to include('reason' => 'component_id')
      expect(first_connection.sent.last).not_to have_key('generation')
    end
  end

  describe 'stale wheel movement' do
    # A page that redraws several times a second advances its generation while
    # wheel notches are in flight. Each notch is a relative movement over one
    # part, so it goes to that part in the current tree, found the same strict
    # way as a stale toggle or button press.
    let(:seen) { Queue.new }
    let(:shown) { { status: false, parts: %w[Timers Players] } }
    let(:page) do
      events = seen
      state = shown
      registry.register(Lich::WebUI::Page.new(owner: owner, id: 'board', title: 'Board') do
        text(content: 'Updated') if state[:status]
        state[:parts].each do |part|
          props = part.is_a?(Hash) ? part.dup : { label: part }
          label = props[:label]
          props[:on] = { scroll: ->(event) { events << [label, event.payload[:delta_y]] } } unless props.delete(:unbound)
          group(**props) do
            text(content: label)
          end
        end
      end)
    end

    def drain
      finished = Queue.new
      runtime.dispatch(owner: owner) { finished << true }
      expect(finished.pop(timeout: 2)).to be(true)
    end

    def taken
      events = []
      events << seen.pop until seen.empty?
      events
    end

    def wheel(address, generation, cid, request, delta = 100)
      runtime.handle(first_connection, type: 'event', page: address, generation: generation, cid: cid, event: 'scroll',
                                       payload: { delta_x: 0, delta_y: delta, state: 0, x: 4, y: 4 }, request: request)
    end

    # Attaches, then refreshes the page as a redraw crossing the notch does.
    # Returns the address, the generation the browser still shows, and the
    # Players part's ID in that tree.
    def attach_and_redraw
      address, render = attach(first_connection, page)
      players = render.fetch('tree').fetch('children').last
      yield if block_given?
      runtime.refresh(page)
      [address, render['generation'], players['cid']]
    end

    def refusal
      first_connection.sent.reverse.find { |message| message['type'] == 'refusal' }
    end

    it 'applies a notch sent against the previous tree to the same part' do
      address, old, players = attach_and_redraw
      expect(first_connection.sent.last['generation']).to be > old

      expect(wheel(address, old, players, 5)).to eq(:queued)
      drain
      expect(taken).to eq([['Players', 100]])
      expect(refusal).to be_nil
    end

    it 'keeps stale and current notches in the order they were sent' do
      address, old, players = attach_and_redraw
      current = first_connection.sent.last['generation']

      expect(wheel(address, old, players, 5)).to eq(:queued)
      expect(wheel(address, current, players, 6, -100)).to eq(:queued)
      drain
      expect(taken).to eq([['Players', 100], ['Players', -100]])
    end

    # A late notch is dropped without an error on screen; one sent against the
    # current tree still says what is wrong.
    { 'disabled' => { label: 'Players', disabled: true }, 'hidden' => { label: 'Players', hidden: true },
      'unbound' => { label: 'Players', unbound: true } }.each do |change, part|
      it "refuses a stale notch over a part #{change} since as stale" do
        address, old, players = attach_and_redraw { shown[:parts] = ['Timers', part] }
        current = first_connection.sent.last['generation']

        expect(wheel(address, old, players, 5)).to eq(:refused)
        expect(refusal).to include('reason' => 'stale_generation', 'generation' => current)
        expect(wheel(address, current, players, 6)).to eq(:refused)
        expect(refusal).to include('reason' => change == 'unbound' ? 'unbound' : 'payload')
        drain
        expect(taken).to be_empty
      end
    end

    it 'follows the part the wheel was over when a line inserted above moves its ID' do
      address, old, players = attach_and_redraw { shown[:status] = true }
      expect(page.render.tree.find(players).props[:label]).to eq('Timers')

      expect(wheel(address, old, players, 5)).to eq(:queued)
      drain
      expect(taken).to eq([['Players', 100]])
    end

    it 'refuses a stale notch over a part the current tree no longer has' do
      address, old, players = attach_and_redraw { shown[:parts] = %w[Timers] }

      expect(wheel(address, old, players, 5)).to eq(:refused)
      drain
      expect(taken).to be_empty
      expect(refusal).to include('reason' => 'stale_generation')
    end

    it 'refuses a stale notch over a part relabelled since' do
      address, old, players = attach_and_redraw { shown[:parts] = %w[Timers Creatures] }

      expect(wheel(address, old, players, 5)).to eq(:refused)
      drain
      expect(taken).to be_empty
    end
  end

  it 'captures a targeted one-shot sensitive submission without bulk disclosure' do
    callbacks = Queue.new
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'login', title: 'Login') do
      password = password_input(key: 'password')
      button(
        key: 'submit', label: 'Log in', submit: [password],
        on: {
          activate: lambda do |event|
            carrier = event.submission[event.submission.cids.first]
            callbacks << [event, carrier, carrier.consume(&:dup)]
          end,
        }
      )
    end)
    address, render = attach(first_connection, page)
    password_cid = render.dig('tree', 'children', 0, 'cid')
    button_cid = render.dig('tree', 'children', 1, 'cid')
    secret = +'canary-credential'
    message = {
      type: 'event', page: address, cid: button_cid, event: 'activate',
      generation: render['generation'], payload: {}, submission: [secret],
    }

    runtime.handle(first_connection, message)
    _callback, carrier, observed = callbacks.pop(timeout: 2) || raise('submission callback did not run')

    expect(carrier).to be_a(Lich::WebUI::SensitiveValue)
    expect(carrier.origin).to eq(:viewer)
    expect(message[:submission].first).to eq('')
    expect(render.to_s).not_to include('canary-credential')
    expect(first_connection.sent.last).to eq('type' => 'clear_sensitive', 'cids' => [password_cid])
    expect(observed).to eq('canary-credential')
    expect(carrier).to be_consumed
  end

  it 'refuses attempts to widen or shorten the registered submission scope' do
    callbacks = Queue.new
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'login', title: 'Login') do
      name = text_input(key: 'name', value: '')
      button(key: 'submit', label: 'Go', submit: [name], on: { activate: ->(_event) { callbacks << true } })
    end)
    address, render = attach(first_connection, page)
    button_cid = render.dig('tree', 'children', 1, 'cid')

    result = runtime.handle(first_connection, {
      type: 'event', page: address, cid: button_cid, event: 'activate',
      generation: render['generation'], payload: {}, submission: [],
    })

    expect(result).to eq(:refused)
    expect(callbacks).to be_empty
    expect(first_connection.sent.last['reason']).to eq('submission_scope')
  end

  it 'refuses submission values on a nonterminal input change' do
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'submit-event', title: 'Submit') do
      text_input(key: 'name', value: '', on: { change: proc {} })
    end)
    address, render = attach(first_connection, page)
    input_cid = render.dig('tree', 'children', 0, 'cid')

    result = runtime.handle(first_connection, {
      type: 'event', page: address, cid: input_cid, event: 'change',
      generation: render['generation'], payload: { value: 'draft' }, submission: ['unrequested'],
    })

    expect(result).to eq(:refused)
    expect(first_connection.sent.last['reason']).to eq('submission_scope')
  end

  it 'removes pages and attachments when their owner terminates' do
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'page', title: 'Page') {})
    address, = attach(first_connection, page)

    expect(runtime.terminate_owner(owner)).to eq([page])
    expect { registry.fetch_address(address) }.to raise_error(Lich::WebUI::Error)
    expect { viewers.fetch(connection_id: first_connection.viewer_id, address: address) }
      .to raise_error(Lich::WebUI::Error)
  end

  it 'renders once and delivers the same generation to every attached viewer on refresh' do
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'shared', title: 'Shared') do
      text(content: 'updated')
    end)
    _address, = attach(first_connection, page)
    _address, = attach(second_connection, page)

    generation = runtime.refresh(page)

    expect(first_connection.sent.last['generation']).to eq(generation)
    expect(second_connection.sent.last['generation']).to eq(generation)
    expect(first_connection.sent.last['tree']).to eq(second_connection.sent.last['tree'])
  end

  it 'replaces logical composite popup page ids with opaque registered addresses only on delivery' do
    registry.register(Lich::WebUI::Page.new(owner: owner, id: 'detail', title: 'Detail') { text(content: 'detail') })
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'main', title: 'Main') do
      composite(width: 100, height: 100, layers: [], popup: { page: 'detail', size: [320, 240] })
    end)

    _address, render = attach(first_connection, page)
    delivered_popup = render.dig('tree', 'children', 0, 'props', 'popup')
    authored_popup = page.last_render.tree.children.first.props[:popup]

    expect(delivered_popup).to include('size' => [320, 240])
    expect(delivered_popup['page']).to match(/\Apage-[0-9a-f]{32}\z/)
    expect(delivered_popup['page']).not_to include('detail')
    expect(authored_popup).to eq(page: 'detail', size: [320, 240])
  end

  it 'resolves viewer-local reads to callback context and requires explicit context elsewhere' do
    observed = Queue.new
    page = nil
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'state', title: 'State') do
      input = text_input(key: 'name', value: '', on: { change: ->(_event) { observed << page.get(input.cid) } })
    end)
    address, render = attach(first_connection, page)
    input_cid = render.dig('tree', 'children', 0, 'cid')

    runtime.handle(first_connection, {
      type: 'event', page: address, cid: input_cid, event: 'change',
      generation: render['generation'], payload: { value: 'Alice' },
    })

    expect(observed.pop(timeout: 2)).to eq('Alice')
    expect { page.get(input_cid) }.to raise_error(Lich::WebUI::AmbiguousViewerError, /explicit viewer/)
    attachment = viewers.attachments_for(page).first
    expect(page.get(input_cid, viewer: attachment.viewer_id)).to eq('Alice')
  end

  it 'accepts Save immediately after blur without invalidating the delivered form' do
    allow(runtime).to receive(:schedule_render) { |_key, **_options, &render| render.call }
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'blur-save', title: 'Form') do
      input = text_input(key: 'name', value: '', on: { change: proc {} })
      button(key: 'save', label: 'Save', submit: [input], on: { activate: proc {} })
    end)
    address, render = attach(first_connection, page)
    input, save = render.fetch('tree').fetch('children')
    runtime.handle(first_connection, type: 'event', page: address, cid: input['cid'],
                                     generation: render['generation'], event: 'change', payload: { value: 'draft' })

    result = runtime.handle(first_connection, type: 'event', page: address, cid: save['cid'],
                                             generation: render['generation'], event: 'activate', payload: {}, submission: ['draft'])

    expect(result).to eq(:queued)
  end

  [["\r\n", "\n"], ["\r", "\n"], ["\n", "\r\n"]].each do |stored_break, submitted_break|
    it "compares textarea #{stored_break.inspect} and #{submitted_break.inspect} without rewriting the snapshot" do
      received = Queue.new
      original = "First#{stored_break}Second"
      submitted = "First#{submitted_break}Second"
      page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'editable-lines', title: 'Form') do
        input = textarea(key: 'text', value: original)
        button(key: 'save', label: 'Save', submit: [input], on: {
          activate: ->(event) { received << event.submission },
        })
      end)
      address, render = attach(first_connection, page)
      input, save = render.fetch('tree').fetch('children')
      result = runtime.handle(first_connection, type: 'event', page: address, cid: save['cid'],
                                               generation: render['generation'], event: 'activate', payload: {}, submission: [submitted])
      expect(result).to eq(:queued)
      snapshot = received.pop(timeout: 2)
      expect(snapshot.input_changes).to be_empty
      expect(snapshot[input['cid']]).to eq(submitted)
    end
  end

  it 'records submission-only changes without invoking native input callbacks' do
    observed = Queue.new
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'snapshot-changes', title: 'Form') do
      input = text_input(key: 'name', value: 'before', on: { change: ->(_event) { observed << :change } })
      button(key: 'save', label: 'Save', submit: [input], on: {
        activate: ->(event) { observed << event.submission },
      })
    end)
    address, render = attach(first_connection, page)
    input, save = render.fetch('tree').fetch('children')
    runtime.handle(first_connection, type: 'event', page: address, cid: save['cid'],
                                     generation: render['generation'], event: 'activate', payload: {}, submission: ['after'])
    snapshot = observed.pop(timeout: 2)
    expect(snapshot).to be_a(Lich::WebUI::Submission)
    expect(snapshot.input_changes.map(&:cid)).to eq([input['cid']])
    expect(snapshot.input_changes).to be_frozen
    expect(snapshot[input['cid']]).to eq('after')
    expect(observed).to be_empty
  end

  [false, true].each do |stale|
    it "preserves table selection, cursor and activation ordering#{stale ? ' when a render crossed them in flight' : ''}" do
      # Make automatic refreshes immediate so a selection redraw cannot hide
      # behind scheduler timing, as it did in the local Chrome run for PR #35.
      allow(runtime).to receive(:schedule_render) { |_key, **_options, &render| render.call }
      observed = Queue.new
      page = nil
      page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'table-activation', title: 'Table') do
        status = text(key: 'status', content: 'waiting')
        table(key: 'spells', columns: [{ key: 'name', label: 'Spell' }],
              rows: [{ key: 'barrier', cells: { name: 'Spirit Barrier' } }], selection: :single,
              on: {
                selection_change: ->(_event) { observed << :selection },
                cursor_change: ->(_event) { observed << :cursor },
                row_activate: lambda { |event|
                  observed << [page.get(event.component.cid, :selected), page.get(event.component.cid, :cursor)]
                  page.set(status.cid, :content, 'activated')
                },
              })
      end)
      address, render = attach(first_connection, page)
      table_cid = render.fetch('tree').fetch('children').last.fetch('cid')
      events = {
        selection_change: { rows: ['barrier'] },
        cursor_change: { row: 'barrier', column: 'name' },
        row_activate: { row: 'barrier', column: 'name' },
      }
      # The events name their row by key, which the newer tree still has, so
      # they apply to it in order instead of being refused and retried.
      runtime.refresh(page) if stale

      events.each do |event, payload|
        expect(runtime.handle(first_connection, type: 'event', page: address, cid: table_cid,
                                               generation: render['generation'], event: event, payload: payload)).to eq(:queued)
      end
      expect(observed.pop(timeout: 2)).to eq(:selection)
      expect(observed.pop(timeout: 2)).to eq(:cursor)
      expect(observed.pop(timeout: 2)).to eq([['barrier'], { row: 'barrier', column: 'name' }])
      Timeout.timeout(2) do
        sleep(0.001) until first_connection.sent.last.dig('tree', 'children', 0, 'props', 'content') == 'activated'
      end
      expect(first_connection.sent.last['generation']).to be > render['generation']
    end
  end

  it 'writes shared state asynchronously and delivers it without changing viewer drafts' do
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'shared', title: 'Shared') do
      text(key: 'status', content: 'before')
      text_input(key: 'draft', value: '')
    end)
    _address, render = attach(first_connection, page)
    status_cid = render.dig('tree', 'children', 0, 'cid')
    draft_cid = render.dig('tree', 'children', 1, 'cid')

    expect(page.set(status_cid, :content, 'after')).to be_nil
    Timeout.timeout(2) do
      sleep(0.001) until first_connection.sent.last.dig('tree', 'children', 0, 'props', 'content') == 'after'
    end

    expect(page.get(status_cid, :content)).to eq('after')
    expect { page.set(draft_cid, :value, 'ambiguous') }
      .to raise_error(Lich::WebUI::AmbiguousViewerError)
  end

  it 'schedules an authoritative render after accepted viewer-state events' do
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'tabs', title: 'Tabs') do
      tabs(names: %w[One Two], selected: 0, on: { select: proc {} }) do
        text(slot: 'One', content: 'one')
        text(slot: 'Two', content: 'two')
      end
    end)
    address, render = attach(first_connection, page)
    tabs_cid = render.dig('tree', 'children', 0, 'cid')

    runtime.handle(first_connection, {
      type: 'event', page: address, cid: tabs_cid, event: 'select',
      generation: render['generation'], payload: { index: 1 },
    })
    Timeout.timeout(2) do
      sleep(0.001) until first_connection.sent.last.dig('tree', 'children', 0, 'props', 'selected') == 1
    end

    expect(first_connection.sent.last.dig('tree', 'children', 0, 'props', 'selected')).to eq(1)
  end

  it 'refuses every server-side read and bulk write of sensitive values' do
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'secret', title: 'Secret') do
      password_input(key: 'password')
    end)
    _address, render = attach(first_connection, page)
    cid = render.dig('tree', 'children', 0, 'cid')

    expect { page.get(cid) }.to raise_error(Lich::WebUI::SensitiveReadError, /write-only/)
    expect { page.set(cid, :value, 'secret') }.to raise_error(Lich::WebUI::SensitiveReadError, /bulk state/)
  end

  it 'delivers attach, detach, and a managed-window user close lifecycle callbacks in order' do
    lifecycle = Queue.new
    callbacks = %i[attach close detach].to_h do |event|
      [event, ->(context) { lifecycle << [context.event, context.payload] }]
    end
    page = registry.register(Lich::WebUI::Page.new(
      owner: owner, id: 'life', title: 'Life', on: callbacks
    ) {})
    address, render = attach(first_connection, page)
    runtime.handle(first_connection, {
      type: 'detach', page: address, generation: render['generation'],
    })
    expect(2.times.map { lifecycle.pop(timeout: 2) }).to eq([[:attach, {}], [:detach, {}]])
    runtime.browser_closed(page)

    expect(lifecycle.pop(timeout: 2)).to eq([:close, { reason: :user }])
  end

  it 'refuses events after disconnect and after page removal with distinct reasons' do
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'races', title: 'Races') do
      button(key: 'go', label: 'Go', on: { activate: proc {} })
    end)
    address, render = attach(first_connection, page)
    button_cid = render.dig('tree', 'children', 0, 'cid')
    message = {
      type: 'event', page: address, cid: button_cid, event: 'activate',
      generation: render['generation'], payload: {},
    }

    runtime.disconnect(first_connection)
    expect(runtime.handle(first_connection, message)).to eq(:refused)
    expect(first_connection.sent.last['reason']).to eq('viewer_gone')

    registry.unregister(owner, page.id)
    expect(runtime.handle(first_connection, message)).to eq(:refused)
    expect(first_connection.sent.last['reason']).to eq('page_gone')
  end

  it 'allows an active callback to finish before owner teardown removes its page' do
    entered = Queue.new
    release = Queue.new
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'ending', title: 'Ending') do
      button(key: 'go', label: 'Go', on: { activate: ->(_event) { entered << true; release.pop(timeout: 2) } })
    end)
    address, render = attach(first_connection, page)
    button_cid = render.dig('tree', 'children', 0, 'cid')
    runtime.handle(first_connection, {
      type: 'event', page: address, cid: button_cid, event: 'activate',
      generation: render['generation'], payload: {},
    })
    expect(entered.pop(timeout: 2)).to be(true)
    teardown = Thread.new { runtime.terminate_owner(owner) }

    expect(registry.fetch_address(address)).to equal(page)
    release << true
    expect(teardown.join(2)).to equal(teardown)
    expect { registry.fetch_address(address) }.to raise_error(Lich::WebUI::Error)
    expect(first_connection.sent.last).to include('type' => 'page_closed', 'reason' => 'owner')
  ensure
    release << true
    teardown&.join(2)
  end

  it 'cancels and cleans up an event queued behind a running callback when the owner terminates' do
    entered, release, ran, cleaned = Queue.new, Queue.new, Queue.new, Queue.new
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'queued-ending', title: 'Ending') do
      # The parked wait outlasts the disposal wait below, so a skipped
      # cancellation fails on disposal instead of racing the callback's timeout.
      button(key: 'go', label: 'Go', on: { activate: ->(_event) { entered << true; release.pop(timeout: 5) } })
      button(key: 'later', label: 'Later', on: { activate: ->(_event) { ran << :queued } })
    end)
    address, render = attach(first_connection, page)
    go_cid, later_cid = render.dig('tree', 'children').map { |child| child['cid'] }
    allow(dispatcher).to receive(:enqueue).and_wrap_original do |original, **options, &work|
      if options[:cid] == later_cid
        cleanup = options[:cleanup]
        options = options.merge(cleanup: -> { cleaned << true; cleanup&.call })
      end
      original.call(**options, &work)
    end
    event = { type: 'event', page: address, event: 'activate', generation: render['generation'], payload: {} }
    expect(runtime.handle(first_connection, event.merge(cid: go_cid))).to eq(:queued)
    expect(entered.pop(timeout: 2)).to be(true)
    expect(runtime.handle(first_connection, event.merge(cid: later_cid))).to eq(:queued)

    teardown = Thread.new { runtime.terminate_owner(owner) }
    # Termination disposes queued work before it waits for the running callback.
    expect(cleaned.pop(timeout: 2)).to be(true)
    release << true
    expect(teardown.join(2)).to equal(teardown)
    expect(teardown.value).to eq([page])
    expect(ran).to be_empty
    expect(cleaned).to be_empty
    expect { registry.fetch_address(address) }.to raise_error(Lich::WebUI::Error)
    expect(registry.pages_for(owner)).to be_empty
    expect(first_connection.sent.last).to include('type' => 'page_closed', 'reason' => 'owner')
  ensure
    release << true
    teardown&.join(2)
  end

  it 'refuses image resources that do not resolve through a registered served root' do
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'image', title: 'Image') do
      image(src: 'https://example.com/hostile.png')
    end)

    expect(runtime.handle(first_connection, {
      type: 'attach', page: registry.address_for(page), version: '2.5.0',
    })).to eq(:refused)
    expect(first_connection.sent.last['reason']).to eq('contract')
  end
  it 'keeps independently placed radio groups exclusive per viewer and rejects contradictory submissions' do
    seen = Queue.new
    page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'radio-options', title: 'Options') do
      first = radio_option(key: 'one', group: 'choice', label: 'One', checked: true,
                           on: { change: ->(event) { seen << [event.component.props[:label], event.payload[:value]] } })
      second = radio_option(key: 'two', group: 'choice', label: 'Two', checked: false,
                            on: { change: ->(event) { seen << [event.component.props[:label], event.payload[:value]] } })
      button(key: 'save', label: 'Save', submit: [first, second], on: { activate: proc {} })
    end)
    address, render = attach(first_connection, page)
    attach(second_connection, page)
    one, two, save = render.fetch('tree').fetch('children')
    request = { type: 'event', page: address, generation: render['generation'], cid: two['cid'], event: 'change', payload: { value: true } }
    expect(runtime.handle(first_connection, request)).to eq(:queued)
    expect(Timeout.timeout(2) { [seen.pop, seen.pop] }).to eq([['One', false], ['Two', true]])
    first, second = viewers.attachments_for(page)
    expect([one, two].map { |node| page.get(node['cid'], viewer: first.viewer_id) }).to eq([false, true])
    expect([one, two].map { |node| page.get(node['cid'], viewer: second.viewer_id) }).to eq([true, false])
    runtime.handle(first_connection, request)
    barrier = Queue.new
    runtime.dispatch(owner: owner) { barrier << true }
    Timeout.timeout(2) { barrier.pop }
    expect(seen).to be_empty
    runtime.handle(first_connection, type: 'event', page: address, generation: render['generation'], cid: save['cid'],
                                     event: 'activate', payload: {}, submission: [true, true])
    expect(first_connection.sent.last).to include('type' => 'refusal', 'reason' => 'submission_scope')
    expect([one, two].map { |node| page.get(node['cid'], viewer: first.viewer_id) }).to eq([false, true])
    runtime.handle(first_connection, request.merge(payload: { value: false }))
    expect(first_connection.sent.last['type']).to eq('refusal')
  end

  it 'refuses a rendered radio group with multiple selected defaults' do
    page = Lich::WebUI::Page.new(owner: owner, id: 'invalid-options', title: 'Options') do
      radio_option(group: 'choice', label: 'One', checked: true)
      radio_option(group: 'choice', label: 'Two', checked: true)
    end
    expect { page.render }.to raise_error(Lich::WebUI::SchemaViolationError, /multiple selected/)
  end
end
