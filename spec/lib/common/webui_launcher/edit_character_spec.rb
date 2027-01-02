# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../spec_helper'
require_relative '../../../login_spec_helper'
require 'common/webui_launcher'
require_relative '../../../support/webui_launcher_fakes'

# Drives Edit Character through the real runtime and the real catalog: viewer
# values live in the runtime, and the catalog gives an entry a new key when its
# name, game, front end or launch command changes.
RSpec.describe Lich::Common::WebUILauncher, 'editing a saved character' do
  # One attached browser. It keeps the renders it is sent.
  viewer_class = Class.new do
    attr_reader :viewer_id, :renders

    def initialize(viewer_id = 'launcher-viewer')
      @viewer_id = viewer_id
      @renders = Queue.new
    end

    def send_text(payload, **)
      message = JSON.parse(payload)
      @renders << message if message['type'] == 'render'
      true
    end

    def close = nil
    def alive? = true
  end

  let(:data_dir) { Dir.mktmpdir('webui-edit-character') }
  let(:keychain) do
    Class.new do
      def self.keychain_available? = false
      def self.retrieve_master_password = nil
    end
  end
  let(:catalog) { described_class::Catalog.new(data_dir: data_dir, master_password_manager: keychain) }
  let(:service) { Lich::WebUI::Service.new }
  let(:launcher) do
    described_class.new(
      data_dir: data_dir, catalog: catalog, service: service, on_launch: proc {}, browser_open: proc { true },
      frontend_locator: WebUISpecSupport::Launcher::ReduxFrontendLocator
    )
  end
  let(:page) { service.registry.pages_for(launcher).fetch(0) }
  let(:viewer) { viewer_class.new }

  before do
    File.write(File.join(data_dir, 'entry.yaml'), YAML.dump(
                                                    'encryption_mode' => 'plaintext',
                                                    'accounts'        => { 'SYNTHETIC' => { 'password' => 'unused', 'characters' => [
                                                      { 'char_name' => 'Aldor', 'game_code' => 'GS3', 'game_name' => 'GemStone IV', 'frontend' => 'stormfront' },
                                                      { 'char_name' => 'Bera', 'game_code' => 'DR', 'game_name' => 'DragonRealms', 'frontend' => 'wizard' },
                                                    ] } }
                                                  ))
    launcher.start
    service.runtime.handle(viewer, type: 'attach', page: service.registry.address_for(page), version: Lich::WebUI::Contract::VERSION)
    @render = viewer.renders.pop(timeout: 2)
  end

  after do
    launcher.close
    service.stop
    FileUtils.remove_entry(data_dir)
  end

  def find(suffix, node = @render['tree'])
    return node if node['cid'].end_with?(suffix)

    node['children'].each do |child|
      found = find(suffix, child)
      return found if found
    end
    nil
  end

  def prop(suffix, name) = find(suffix)['props'][name]

  # Sends one event, then keeps the first later render the block accepts.
  def act(suffix, event, payload: {}, submission: nil)
    message = { type: 'event', page: service.registry.address_for(page), generation: @render['generation'],
                cid: find(suffix)['cid'], event: event, payload: payload }
    message[:submission] = submission if submission
    service.runtime.handle(viewer, message)
    return unless block_given?

    loop do
      @render = viewer.renders.pop(timeout: 2) or raise "no accepted render after #{suffix} #{event}"
      break if yield
    end
  end

  def edit(name)
    row = prop('table:accounts-table', 'rows').find { |item| item['cells']['character'] == name }
    act('table:accounts-table', 'selection_change', payload: { rows: [row['key']] }) { !prop('button:accounts-edit', 'disabled') }
    act('button:accounts-edit', 'activate') { account_tab == 1 }
  end

  def back = act('button:character-back', 'activate') { account_tab.zero? }

  # Submits the form as shown, with the given fields changed, in the form's own
  # submission order, as a browser does.
  def submit(changes, &accepted)
    fields = %w[select:character-account text_input:character-name select:character-game
                select:character-frontend text_input:character-custom text_input:character-custom-dir]
    values = fields.map { |field| changes.fetch(field[/character-(.+)/, 1], prop(field, 'value')) }
    act('button:character-save', 'activate', submission: values, &accepted)
  end

  # A saved edit leaves no character selected.
  def save(changes) = submit(changes) { prop('button:accounts-edit', 'disabled') }

  def account_tab = prop('tabs:account-management-tabs', 'selected')
  def shown = %w[text_input:character-name select:character-game select:character-frontend].map { |field| prop(field, 'value') }

  def stored(name)
    entry = catalog.entries.find { |item| item.char_name == name }
    [entry.char_name, entry.game_code, entry.frontend]
  end

  it 'opens the form with the saved values and returns to the list' do
    expect(account_tab).to eq(0)
    edit('Bera')
    expect(shown).to eq(%w[Bera DR wizard])

    back
    expect(prop('button:accounts-edit', 'disabled')).to be(true)
    # A row left highlighted could not be chosen again: clicking it sends nothing.
    expect(prop('table:accounts-table', 'selected')).to eq([])

    edit('Aldor')
    expect(shown).to eq(%w[Aldor GS3 stormfront])
    back
    edit('Bera')
    expect(shown).to eq(%w[Bera DR wizard])
  end

  # The entry key covers the front end, so saving it back gives the entry its
  # first key again; the form must not bring back what was submitted under it.
  it 'shows the saved front end after it is changed and changed back' do
    edit('Aldor')
    save('frontend' => 'wizard')
    edit('Aldor')
    expect(shown).to eq(%w[Aldor GS3 wizard])
    save('frontend' => 'stormfront')
    expect(stored('Aldor')).to eq(%w[Aldor GS3 stormfront])

    edit('Aldor')
    expect(shown).to eq(%w[Aldor GS3 stormfront])
  end

  it 'keeps the submitted values after a refused save and drops them after Back' do
    edit('Aldor')
    submit('name' => '', 'frontend' => 'wizard') { prop('select:character-frontend', 'value') == 'wizard' }
    expect(shown).to eq(['', 'GS3', 'wizard'])
    expect(stored('Aldor')).to eq(%w[Aldor GS3 stormfront])

    back
    edit('Aldor')
    expect(shown).to eq(%w[Aldor GS3 stormfront])
  end

  # The launch directory is not part of the entry key, so the row keeps its key
  # and would stay highlighted, with Edit Character disabled.
  it 'clears the row highlight after saving a change that keeps the entry key' do
    edit('Aldor')
    key = prop('table:accounts-table', 'selected').first
    save('custom-dir' => '/tmp/aldor')

    expect(catalog.entries.find { |entry| entry.key == key }.custom_launch_dir).to eq('/tmp/aldor')
    expect(prop('table:accounts-table', 'selected')).to eq([])
  end

  it 'reports no failure when the window closes while its edit is being saved' do
    edit('Aldor')
    allow(catalog).to receive(:update_character).and_wrap_original do |original, *arguments|
      service.runtime.handle(viewer, type: 'detach', page: service.registry.address_for(page))
      original.call(*arguments)
    end
    finished = Queue.new
    %i[complete fail_operation].each do |outcome|
      allow(launcher).to receive(outcome).and_wrap_original do |original, *arguments, **options, &work|
        original.call(*arguments, **options, &work).tap { finished << outcome }
      end
    end
    submit('frontend' => 'wizard')

    expect(finished.pop(timeout: 2)).to eq(:complete)
    expect(stored('Aldor')).to eq(%w[Aldor GS3 wizard])
    expect(launcher.send(:render_state)[:notice]).to be_nil
  end
end
