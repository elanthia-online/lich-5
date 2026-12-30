# frozen_string_literal: true

require 'rspec'

# saved_login_tab.rb loads LoginHelpers, which installs gem requirements at
# load time; the runtime defines that method, this spec runs without it.
module Lich
  module Util
    unless respond_to?(:install_gem_requirements)
      def self.install_gem_requirements(*)
        true
      end
    end
  end
end

require_relative '../../../../lib/common/front-end'
require_relative '../../../../lib/common/frontend_locator'
require_relative '../../../../lib/common/gui/utilities'
require_relative '../../../../lib/common/gui/components'
require_relative '../../../../lib/common/gui/saved_login_tab'

# Both saved-entry row builders run for real, against GTK widget doubles that
# record every label's text. The list layout (Tab Layout off) and the tab
# layout must agree on how a retired entry is shown, and neither may change
# the saved entry.
RSpec.describe Lich::Common::GUI::SavedLoginTab, 'saved-entry rows' do
  # Stands in for every GTK widget: records label text, accepts any call.
  let(:widget_class) do
    Class.new do
      attr_reader :text

      def self.labels
        @labels ||= []
      end

      def initialize(*args)
        @text = args.first
        self.class.labels << @text if self.class.name_hint == :label
      end

      class << self
        attr_accessor :name_hint
      end

      def method_missing(*) = self

      def respond_to_missing?(*) = true
    end
  end

  let(:label_class) do
    klass = Class.new(widget_class)
    klass.name_hint = :label
    klass
  end

  let(:labels) { label_class.labels }

  before do
    gtk = Module.new
    %i[Box Button Paned Separator Adjustment Viewport ScrolledWindow CssProvider].each do |name|
      gtk.const_set(name, Class.new(widget_class))
    end
    gtk.const_set(:Label, label_class)
    gtk.const_set(:StyleProvider, Module.new.tap { |m| m.const_set(:PRIORITY_USER, 600) })
    stub_const('Gtk', gtk)

    allow(Lich::Common::GUI::LoginTabUtils).to receive(:setup_play_button_handler)
    allow(Lich::Common::GUI::LoginTabUtils).to receive(:setup_remove_button_handler)
    allow(Lich::Common::GUI::Components).to receive(:create_button) { Gtk::Button.new }
  end

  # The historical name a GSX entry was saved with, and a live DragonRealms
  # Platinum control.
  let(:gsx_entry) do
    { user_id: 'TESTACCOUNT', char_name: 'Ada', game_code: 'GSX', game_name: 'GemStone IV Platinum',
      frontend: 'stormfront', custom_launch: nil }
  end
  let(:drx_entry) do
    { user_id: 'TESTACCOUNT', char_name: 'Bryn', game_code: 'DRX', game_name: 'DragonRealms Platinum',
      frontend: 'stormfront', custom_launch: nil }
  end

  def tab_without_window(entries)
    tab = described_class.allocate
    tab.instance_variable_set(:@entry_data, entries)
    tab.instance_variable_set(:@callbacks, Struct.new(:on_play, :on_remove).new(proc {}, proc {}))
    tab.instance_variable_set(:@favorites_enabled, false)
    tab.instance_variable_set(:@ui_config, Struct.new(:theme_state).new(true))
    tab.instance_variable_set(:@account_book, Gtk::Box.new)
    tab
  end

  it 'shows a retired entry by its code in the list layout and keeps the saved name for a live one' do
    entries = [gsx_entry, drx_entry].map(&:dup)

    tab_without_window(entries).send(:create_list_layout, nil)

    expect(labels).to include('Ada (GSX, Wrayth)', 'Bryn (DragonRealms Platinum, Wrayth)')
    expect(labels.join("\n")).not_to include('GemStone IV Platinum')
    expect(entries).to eq([gsx_entry, drx_entry])
  end

  it 'shows a retired entry by its code in the tab layout and the realm for a live one' do
    entries = [gsx_entry, drx_entry].map(&:dup)
    tab = tab_without_window(entries)

    entries.each { |entry| tab.send(:create_character_entry, Gtk::Box.new, entry) }

    expect(labels).to include('GSX', 'DR Platinum')
    expect(labels.join("\n")).not_to include('GemStone IV Platinum')
    expect(entries).to eq([gsx_entry, drx_entry])
  end
end
