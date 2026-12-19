# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../spec_helper'
require_relative '../../../login_spec_helper'
require 'common/webui_launcher'
require 'common/authentication/eaccess'
require_relative '../../../support/webui_launcher_fakes'

# Create Character and Refresh Characters, driven through the rendered page
# (buttons, dialogs and their declared submissions) against a real Catalog on
# a temporary entry.yaml. Only the game server, frontend discovery and the
# process launchers are stubbed.
RSpec.describe Lich::Common::WebUILauncher, 'account character tools' do
  # Offers every GUI frontend; the ones in `installed` resolve to an executable.
  let(:locator) do
    installed = %w[stormfront wizard saga]
    resolution = Data.define(:frontend_id) do
      def executable_path = '/fixture/frontend'
      def source = :detected
    end
    Class.new do
      define_singleton_method(:available) { |gui_selectable:, refresh:| installed.map { |id| resolution.new(id) } } # rubocop:disable Lint/UnusedBlockArgument
      define_singleton_method(:resolve) { |frontend, refresh: false| resolution.new(frontend) if installed.include?(frontend) } # rubocop:disable Lint/UnusedBlockArgument
    end
  end
  let(:data_dir) { Dir.mktmpdir('webui-chargen') }
  let(:path) { File.join(data_dir, 'entry.yaml') }
  let(:catalog) { described_class::Catalog.new(data_dir: data_dir) }
  let(:auth_calls) { [] }
  let(:authenticator) do
    calls = auth_calls
    result = -> { auth_result }
    Class.new do
      define_singleton_method(:authenticate) do |**arguments|
        calls << arguments.transform_values { |value| value.is_a?(String) ? value.dup : value }
        value = result.call
        value.respond_to?(:call) ? value.call(arguments) : value
      end
    end
  end
  let(:prepared) { [] }
  let(:launch_data) do
    recorded = prepared
    Class.new do
      define_singleton_method(:prepare) do |auth, frontend, custom, dir|
        recorded << [auth, frontend, custom, dir]
        ['KEY=launch', "FRONTEND=#{frontend}"]
      end
    end
  end
  let(:spawns) { [] }
  let(:session_launcher) do
    recorded = spawns
    Class.new do
      define_singleton_method(:launch) do |launch, launch_context:|
        recorded << [launch, launch_context]
        { ok: true, pid: 4321 }
      end
    end
  end
  let(:launches) { [] }
  let(:persistent) { false }
  let(:launcher) do
    described_class.new(
      data_dir: data_dir, catalog: catalog, service: WebUISpecSupport::Launcher::WorkflowService.new,
      authenticator: authenticator, launch_data: launch_data, session_launcher: session_launcher,
      executor: WebUISpecSupport::Launcher::ImmediateExecutor.new, browser_open: proc { true },
      on_launch: ->(launch, origin) { launches << [origin, launch] }, frontend_locator: locator,
      persistent: persistent, logger: ->(*) {}
    )
  end

  let(:accounts) do
    {
      'DOUG'  => { 'password' => 'doug-secret', 'characters' => [
        { 'char_name' => 'Ann', 'game_code' => 'DR', 'game_name' => 'DragonRealms', 'frontend' => 'wizard' },
        { 'char_name' => 'Bob', 'game_code' => 'DR', 'game_name' => 'DragonRealms', 'frontend' => 'wizard',
          'is_favorite' => true, 'favorite_order' => 1 },
        { 'char_name' => 'Cy', 'game_code' => 'GS3', 'game_name' => 'GemStone IV', 'frontend' => 'stormfront',
          'is_favorite' => true, 'favorite_order' => 2 },
      ] },
      'EMPTY' => { 'password' => 'empty-secret', 'characters' => [] },
    }
  end

  before { File.write(path, YAML.dump('encryption_mode' => 'plaintext', 'accounts' => accounts)) }

  after do
    launcher.close
    FileUtils.remove_entry(data_dir)
  end

  def render = launcher.send(:build_page).render

  def control(rendered, suffix)
    rendered.tree.each.find { |node| node.cid.end_with?(suffix) }
  end

  def event(payload = {}, values = {})
    WebUISpecSupport::Launcher::Event.new('viewer', payload, Lich::WebUI::Submission.new(viewer_id: 'viewer', values: values))
  end

  # Selects an account's row in the Accounts table, the way a click does.
  def select_row(key)
    rendered = render
    table = control(rendered, 'table:accounts-table')
    rendered.bindings.fetch([table.cid, :selection_change]).call(event(rows: [key]))
  end

  def click(key)
    rendered = render
    button = control(rendered, "button:#{key}")
    expect(button.props[:disabled]).to be(false)
    rendered.bindings.fetch([button.cid, :activate]).call(event)
  end

  # Answers the open dialog with `button`, filling its declared fields by key.
  def respond(dialog_key, button, fields = {})
    rendered = render
    dialog = control(rendered, "dialog:#{dialog_key}")
    cids = rendered.submissions.fetch(dialog.cid)
    values = cids.to_h do |cid|
      suffix = cid.split('/').last
      [cid, fields.fetch(suffix) { control(rendered, suffix).props[suffix.start_with?('checkbox:') ? :checked : :value] }]
    end
    rendered.bindings.fetch([dialog.cid, :response]).call(event({ button: button }, values))
  end

  def modal = launcher.send(:render_state)[:modal]
  def notice = launcher.send(:render_state)[:notice]
  def saved = YAML.safe_load_file(path).dig('accounts', 'DOUG', 'characters')
  def ann_key = launcher.send(:render_state)[:entries].find { |entry| entry.char_name == 'Ann' }.key

  describe 'the account buttons' do
    it 'stay disabled until an account or one of its characters is selected' do
      rendered = render
      expect(control(rendered, 'button:accounts-create-character').props[:disabled]).to be(true)
      expect(control(rendered, 'button:accounts-refresh-characters').props[:disabled]).to be(true)

      select_row(ann_key)
      expect(control(render, 'button:accounts-create-character').props[:disabled]).to be(false)
      expect(control(render, 'button:accounts-refresh-characters').props[:disabled]).to be(false)
    end
  end

  describe 'Create Character' do
    it "opens on the account's most-played game and most-used frontend" do
      select_row(ann_key)
      click('accounts-create-character')

      rendered = render
      expect(control(rendered, 'select:generator-game').props[:value]).to eq('DR')
      expect(control(rendered, 'select:generator-frontend').props[:value]).to eq('wizard')
      expect(control(rendered, 'dialog:create-character-dialog').props[:body]).to include('Account: DOUG', 'close Saga first')
    end

    it 'opens on GS Prime and stormfront for an account with no characters' do
      select_row(described_class::Catalog.account_key('EMPTY'))
      click('accounts-create-character')

      expect(modal).to include(account: 'EMPTY', game_code: 'GS3', frontend: 'stormfront')
    end

    it 'enters the generator with the chosen game and frontend and hands the session off' do
      select_row(ann_key)
      click('accounts-create-character')
      respond('create-character-dialog', 'create', 'select:generator-game' => 'GS3', 'select:generator-frontend' => 'saga')

      expect(auth_calls).to eq([{ account: 'DOUG', password: 'doug-secret', game_code: 'GS3', generator: true }])
      expect(prepared).to eq([[auth_result, 'saga', nil, nil]])
      expect(launches).to eq([[:generator, ['KEY=launch', 'FRONTEND=saga']]])
      expect(launcher.lifecycle).to eq(:closed)
    end

    context 'with persistent launcher mode' do
      let(:persistent) { true }

      it 'spawns the child as --login NEW --account= and keeps the launcher open' do
        select_row(described_class::Catalog.account_key('EMPTY'))
        click('accounts-create-character')
        respond('create-character-dialog', 'create', 'select:generator-game' => 'DR')

        expect(launches).to be_empty
        launch, context = spawns.fetch(0)
        expect(context).to include(generator: true, user_id: 'EMPTY', game_code: 'DR', frontend: 'stormfront')
        args = Lich::Common::SessionLauncher.send(:build_spawn_args, '/lich.rbw', launch.to_h { |line| line.split('=', 2) }, context)
        expect(args.first(4)).to eq(['/lich.rbw', '--login', 'NEW', '--account=EMPTY'])
        expect(launcher.lifecycle).not_to eq(:closed)
        expect(modal).to be_nil
        expect(notice[:text]).to eq('Session launched.')
      end
    end

    it 'abandons the launch when Cancel is pressed while the generator login is running' do
      self.auth_result = lambda do |_|
        respond('create-character-dialog', 'cancel')
        { 'key' => 'generator-key' }
      end
      select_row(ann_key)
      click('accounts-create-character')
      respond('create-character-dialog', 'create')

      expect(auth_calls.length).to eq(1)
      expect(launches).to be_empty
      expect(launcher.lifecycle).not_to eq(:closed)
      expect(modal).to be_nil
      expect(launcher.active_operations).to be_empty
    end

    context 'with persistent launcher mode, cancelled during the login' do
      let(:persistent) { true }

      it 'starts no child session' do
        self.auth_result = lambda do |_|
          respond('create-character-dialog', 'cancel')
          { 'key' => 'generator-key' }
        end
        select_row(ann_key)
        click('accounts-create-character')
        respond('create-character-dialog', 'create')

        expect(spawns).to be_empty
        expect(notice).to be_nil
        expect(launcher.active_operations).to be_empty
      end
    end

    it 'explains an account that cannot create a character on that game' do
      self.auth_result = ->(_) { raise Lich::Common::Authentication::FatalAuthError, 'Error(GENERATOR_NOT_AVAILABLE)' }
      select_row(ann_key)
      click('accounts-create-character')
      respond('create-character-dialog', 'create', 'select:generator-game' => 'DRF')

      expect(modal[:error]).to eq("This account can't create a character on DR Fallen. It needs a subscription or trial for that game.")
      expect(modal).to include(kind: :create_character, game_code: 'DRF')
      expect(launches).to be_empty
    end

    it 'refuses a frontend that is not installed before logging in' do
      select_row(ann_key)
      click('accounts-create-character')
      respond('create-character-dialog', 'create', 'select:generator-frontend' => 'profanity')

      expect(modal[:error]).to match(/is not available on this computer/)
      expect(auth_calls).to be_empty
    end

    it 'refuses a game the dialog did not offer, and cancels without logging in' do
      select_row(ann_key)
      click('accounts-create-character')
      respond('create-character-dialog', 'create', 'select:generator-game' => 'GSX')
      expect(modal[:error]).to eq('Choose a supported game.')

      respond('create-character-dialog', 'cancel')
      expect(modal).to be_nil
      expect(auth_calls).to be_empty
    end

    it 'shows the locked-master hint when enhanced encryption is locked' do
      File.write(path, YAML.dump('encryption_mode' => 'enhanced', 'accounts' => accounts))
      allow(Lich::Common::GUI::MasterPasswordManager).to receive(:retrieve_master_password).and_return(nil)
      launcher.refresh_catalog
      select_row(ann_key)
      click('accounts-create-character')
      respond('create-character-dialog', 'create')

      expect(modal[:error]).to eq(described_class::MASTER_PASSWORD_LOCKED_HINT)
      expect(auth_calls).to be_empty
    end
  end

  describe 'Refresh Characters' do
    def server_list(enumerated, *chars, incomplete: [])
      Lich::Common::Authentication::EAccess::LegacyCharacterList.new(enumerated, incomplete).concat(
        chars.map { |name, code| { char_name: name, game_code: code, game_name: code == 'DR' ? 'DragonRealms' : 'GemStone IV' } }
      )
    end

    def refresh_with(fields = {})
      select_row(ann_key)
      click('accounts-refresh-characters')
      respond('refresh-characters-dialog', 'refresh', fields)
    end

    it 'saves only characters not stored under any frontend, with the chosen frontend' do
      self.auth_result = server_list(%w[DR GS3], %w[ann DR], %w[Bob DR], %w[Cy GS3], %w[Dee DR])
      refresh_with('select:refresh-frontend' => 'saga')

      expect(auth_calls).to eq([{ account: 'DOUG', password: 'doug-secret', legacy: true }])
      expect(saved.map { |char| [char['char_name'], char['frontend']] })
        .to eq([%w[Ann wizard], %w[Bob wizard], %w[Cy stormfront], %w[Dee saga]])
      expect(notice[:text]).to eq('Characters refreshed for account DOUG (1 added, 4 found).')
      expect(modal).to be_nil
      expect(launcher.send(:render_state)[:entries].map(&:char_name)).to include('Dee')
    end

    it 'leaves unlisted characters alone unless Prune is checked' do
      self.auth_result = server_list(%w[DR GS3], %w[Ann DR])
      refresh_with

      expect(saved.map { |char| char['char_name'] }).to eq(%w[Ann Bob Cy])
      expect(notice[:text]).to eq('Characters refreshed for account DOUG (no new characters, 1 found).')
    end

    it 'with Prune, removes characters the server no longer lists and renumbers favorites' do
      self.auth_result = server_list(%w[DR GS3], %w[Ann DR], %w[Cy GS3])
      refresh_with('checkbox:refresh-prune' => true)

      expect(saved.map { |char| char['char_name'] }).to eq(%w[Ann Cy])
      expect(saved.last['favorite_order']).to eq(1)
      expect(notice[:text]).to eq('Characters refreshed for account DOUG (no new characters, 1 removed, 2 found).')
    end

    it 'with Prune, keeps characters on an instance whose list came back incomplete and says so' do
      self.auth_result = server_list(%w[DR], %w[Ann DR], incomplete: %w[GS3])
      refresh_with('checkbox:refresh-prune' => true)

      expect(saved.map { |char| char['char_name'] }).to eq(%w[Ann Cy])
      expect(notice[:text]).to include('1 removed', 'Nothing was removed on GS3')
    end

    it 'keeps a character saved while the server was being asked' do
      self.auth_result = lambda do |_|
        catalog.add_character('DOUG', char_name: 'Late', game_code: 'DR', game_name: 'DragonRealms', frontend: 'wizard')
        server_list(%w[DR GS3], %w[Ann DR], %w[Bob DR], %w[Cy GS3], %w[Late DR])
      end
      refresh_with('checkbox:refresh-prune' => true)

      expect(saved.map { |char| char['char_name'] }).to eq(%w[Ann Bob Cy Late])
      expect(notice[:text]).to include('no new characters, 0 removed')
    end

    it 'with Prune, writes nothing when Cancel is pressed while the server is being asked, and can run again' do
      self.auth_result = lambda do |_|
        respond('refresh-characters-dialog', 'cancel')
        server_list(%w[DR GS3], %w[Ann DR], %w[Cy GS3])
      end
      before = File.read(path)
      refresh_with('checkbox:refresh-prune' => true)

      expect(File.read(path)).to eq(before)
      expect(modal).to be_nil
      expect(notice).to be_nil
      expect(launcher.active_operations).to be_empty

      self.auth_result = server_list(%w[DR GS3], %w[Ann DR], %w[Cy GS3])
      refresh_with('checkbox:refresh-prune' => true)
      expect(saved.map { |char| char['char_name'] }).to eq(%w[Ann Cy])
    end

    it 'shows a write that was admitted before a late Cancel' do
      self.auth_result = server_list(%w[DR GS3], %w[Ann DR], %w[Cy GS3])
      allow(launcher).to receive(:complete).and_wrap_original do |original, operation, &block|
        respond('refresh-characters-dialog', 'cancel') if operation.kind == :refresh_characters && modal
        original.call(operation, &block)
      end
      refresh_with('checkbox:refresh-prune' => true)

      expect(saved.map { |char| char['char_name'] }).to eq(%w[Ann Cy])
      expect(launcher.send(:render_state)[:entries].map(&:char_name)).to contain_exactly('Ann', 'Cy')
      expect(modal).to be_nil
      expect(launcher.active_operations).to be_empty
    end

    it 'keeps the dialog open with the reason, and entry.yaml untouched, when the server returns nothing' do
      self.auth_result = []
      before = File.read(path)
      refresh_with('checkbox:refresh-prune' => true)

      expect(modal).to include(kind: :refresh_characters, prune: true, error: 'Authentication failed or no characters found')
      expect(File.read(path)).to eq(before)
      expect(launcher.active_operations).to be_empty
    end
  end

  def auth_result=(value)
    @auth_result_override = value
  end

  def auth_result
    defined?(@auth_result_override) ? @auth_result_override : { 'key' => 'generator-key' }
  end
end
