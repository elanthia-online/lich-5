# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../spec_helper'
require_relative '../../../login_spec_helper'
require 'common/webui_launcher'
require_relative '../../../support/webui_launcher_fakes'

# The Accounts table sorts like the GTK Account Manager did: an account's
# characters stay together, Character or Game orders them inside the account,
# and the choice is remembered for the next launch.
RSpec.describe Lich::Common::WebUILauncher, 'accounts table sort' do
  let(:entry_class) { WebUISpecSupport::Launcher::Entry }
  let(:entries) do
    [
      entry_class.new('e-zed', 'BETA', 'Zed', 'GS3', 'GemStone IV', 'stormfront', nil, nil, false, nil),
      entry_class.new('e-mia', 'ALPHA', 'Mia', 'GS3', 'GemStone IV', 'stormfront', nil, nil, false, nil),
      entry_class.new('e-abe', 'BETA', 'abe', 'DR', 'DragonRealms', 'wizard', nil, nil, false, nil),
      entry_class.new('e-bo', 'ALPHA', 'Bo', 'DR', 'DragonRealms', 'wizard', nil, nil, false, nil),
    ]
  end
  let(:stored_sort) { nil }
  let(:catalog) do
    stored = stored_sort
    Class.new(WebUISpecSupport::Launcher::ReduxCatalogFixture) do
      define_method(:accounts_sort) { stored }
      define_method(:update_accounts_sort) do |column, direction|
        @mutations << [:accounts_sort, column, direction]
        true
      end
    end.new(entries: entries)
  end
  let(:launcher) do
    described_class.new(data_dir: '/fixture', catalog: catalog, on_launch: proc {}, browser_open: proc { true },
                        service: WebUISpecSupport::Launcher::WorkflowService.new,
                        executor: WebUISpecSupport::Launcher::ImmediateExecutor.new,
                        frontend_locator: WebUISpecSupport::Launcher::ReduxFrontendLocator)
  end

  after { launcher.close }

  def render = launcher.send(:build_page).render

  def table(rendered = render)
    rendered.tree.each.find { |node| node.cid.end_with?('table:accounts-table') }
  end

  def characters = table.props[:rows].map { |row| row[:cells]['character'] }

  def choose(column, direction)
    rendered = render
    event = WebUISpecSupport::Launcher::Event.new(
      'viewer', { column: column, direction: direction }, Lich::WebUI::Submission.new(viewer_id: 'viewer', values: {})
    )
    rendered.bindings.fetch([table(rendered).cid, :sort_change]).call(event)
  end

  it 'offers Account, Character and Game for sorting and keeps the saved order until one is chosen' do
    props = table.props
    sortable = props[:columns].select { |column| column[:sortable] }.map { |column| column[:key] }

    expect(props[:sortable]).to be(true)
    expect(props[:sort_mode].to_s).to eq('model')
    expect(sortable).to eq(%w[account character game])
    expect(props[:sort]).to be_nil
    expect(characters).to eq(%w[Zed Mia abe Bo])
  end

  it 'keeps each account together and orders its characters by the chosen column' do
    choose('character', 'asc')
    expect(characters).to eq(%w[Bo Mia abe Zed])
    expect(table.props[:sort].transform_values(&:to_s)).to eq(column: 'character', direction: 'asc')

    choose('character', 'desc')
    expect(characters).to eq(%w[Mia Bo Zed abe])

    choose('game', 'asc')
    expect(characters).to eq(%w[Bo Mia abe Zed])
  end

  it 'orders the accounts themselves by the Account column, characters by name inside each' do
    choose('account', 'desc')

    expect(table.props[:rows].map { |row| row[:cells]['account'] }).to eq(%w[BETA BETA ALPHA ALPHA])
    expect(characters).to eq(%w[abe Zed Bo Mia])
  end

  it 'remembers the choice through the catalog and ignores a column the table does not sort' do
    choose('game', 'desc')
    choose('frontend', 'asc')

    expect(catalog.mutations).to eq([[:accounts_sort, 'game', 'desc']])
    expect(table.props[:sort].transform_values(&:to_s)).to eq(column: 'game', direction: 'desc')
  end

  context 'when a sort was saved by an earlier launch' do
    let(:stored_sort) { { column: 'character', direction: 'desc' } }

    it 'opens already sorted' do
      expect(characters).to eq(%w[Mia Bo Zed abe])
      expect(table.props[:sort].transform_values(&:to_s)).to eq(column: 'character', direction: 'desc')
    end
  end
end

RSpec.describe Lich::Common::WebUILauncher::Catalog, 'accounts sort setting' do
  let(:real_catalog) { described_class.new(data_dir: Dir.tmpdir) }

  it 'stores and reads the sort choice, and refuses an unknown column or direction' do
    expect(real_catalog.update_accounts_sort('game', 'desc')).to be(true)
    expect(real_catalog.accounts_sort).to eq(column: 'game', direction: 'desc')

    expect(real_catalog.update_accounts_sort('frontend', 'asc')).to be(false)
    expect(real_catalog.update_accounts_sort('game', 'sideways')).to be(false)
    expect(real_catalog.accounts_sort).to eq(column: 'game', direction: 'desc')
  end

  it 'reads an unusable stored value as no choice' do
    Lich.db.execute("INSERT OR REPLACE INTO lich_settings(name,value) values('#{described_class::ACCOUNTS_SORT_SETTING}',?);",
                    ['frontend:asc'])

    expect(real_catalog.accounts_sort).to be_nil
  end

  it 'reports a failed store and a failed read without raising' do
    failing = Class.new do
      def get_first_value(_query) = raise(IOError, 'synthetic')
      def execute(*_arguments) = raise(IOError, 'synthetic')
    end.new
    allow(Lich).to receive(:db).and_return(failing)

    expect(real_catalog.update_accounts_sort('game', 'asc')).to be(false)
    expect(real_catalog.accounts_sort).to be_nil
  end
end
