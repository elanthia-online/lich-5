# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../spec_helper'
require_relative '../../../login_spec_helper'
require 'common/webui_launcher/catalog'

RSpec.describe Lich::Common::WebUILauncher::Catalog, 'Play in UberSuite setting' do
  let(:catalog) { described_class.new(data_dir: Dir.tmpdir) }

  it 'is off until turned on, and stores both values through the launcher setting path' do
    expect(catalog.ubersuite_play?).to be(false)

    expect(catalog.update_launcher_setting(:ubersuite_play, true)).to be(true)
    expect(catalog.ubersuite_play?).to be(true)

    expect(catalog.update_launcher_setting(:ubersuite_play, false)).to be(true)
    expect(catalog.ubersuite_play?).to be(false)
  end

  it 'reports a failed store and a failed read as off without raising' do
    failing = Class.new do
      def get_first_value(_query) = raise(IOError, 'synthetic')
      def execute(*_arguments) = raise(IOError, 'synthetic')
    end.new
    allow(Lich).to receive(:db).and_return(failing)

    expect(catalog.update_launcher_setting(:ubersuite_play, true)).to be(false)
    expect(catalog.ubersuite_play?).to be(false)
  end
end
