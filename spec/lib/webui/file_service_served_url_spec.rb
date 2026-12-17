# frozen_string_literal: true

require_relative '../../spec_helper'
require 'tmpdir'
require 'fileutils'
require 'webui'

# FileService#served_url? answers a render's image-source check and remembers
# accepted URLs between renders. These examples hold it to the answer of a full
# resolve, except for the one documented window, and keep the server's own
# per-request check (#resolve) free of it.
RSpec.describe Lich::WebUI::FileService, '#served_url?' do
  let(:owner) { Object.new }

  around do |example|
    Dir.mktmpdir('webui-served') do |root|
      @root = root
      FileUtils.mkdir_p(File.join(root, 'icons'))
      FileUtils.mkdir_p(File.join(root, 'other'))
      File.binwrite(File.join(root, 'icons', 'a.png'), 'png')
      File.binwrite(File.join(root, 'icons', 'b.png'), 'png')
      File.binwrite(File.join(root, 'icons', 'notes.txt'), 'text')
      example.run
    end
  end

  let(:service) do
    described_class.new(application_roots: [@root]).tap { |files| files.register('icons', File.join(@root, 'icons'), owner: owner) }
  end

  def counting_realpath
    service # registers its route first; registration resolves directories too
    count = 0
    allow(File).to receive(:realpath).and_wrap_original do |original, *args|
      count += 1
      original.call(*args)
    end
    -> { count }
  end

  it 'gives the answer resolve_url gives, for accepted and refused URLs alike' do
    urls = [
      '/files/icons/a.png', '/files/icons/b.png', '/files/icons/missing.png', '/files/icons/notes.txt',
      '/files/icons/../other/x.png', '/files/unknown/a.png', 'https://example.com/a.png', '', nil
    ]
    2.times do
      expect(urls.map { |url| service.served_url?(url) }).to eq(urls.map { |url| !service.resolve_url(url).nil? })
    end
  end

  it 'resolves an accepted URL once and then only checks that the file is still there' do
    realpaths = counting_realpath
    5.times { expect(service.served_url?('/files/icons/a.png')).to be(true) }
    expect(realpaths.call).to eq(1)
  end

  it 'notices a deleted file on the very next check' do
    service.served_url?('/files/icons/a.png')
    File.delete(File.join(@root, 'icons', 'a.png'))

    expect(service.served_url?('/files/icons/a.png')).to be(false)
  end

  it 'notices a removed link whose target is still there' do
    link = File.join(@root, 'icons', 'link.png')
    begin
      File.symlink(File.join(@root, 'icons', 'a.png'), link)
    rescue NotImplementedError, Errno::EACCES, Errno::EPERM => e
      skip "File.symlink is unavailable to this account (#{e.class}); needs the platform symlink privilege"
    end
    expect(service.served_url?('/files/icons/link.png')).to be(true)
    File.delete(link)

    expect(service.served_url?('/files/icons/link.png')).to be(false)
  end

  it 'never remembers a refusal' do
    expect(service.served_url?('/files/icons/new.png')).to be(false)
    File.binwrite(File.join(@root, 'icons', 'new.png'), 'png')

    expect(service.served_url?('/files/icons/new.png')).to be(true)
  end

  {
    'unregister'                      => ->(files, owner, _root) { files.unregister('icons', owner: owner) },
    'revoke_owner'                    => ->(files, owner, _root) { files.revoke_owner(owner) },
    'clear!'                          => ->(files, _owner, _root) { files.clear! },
    'a register that moves the alias' => ->(files, owner, root) { files.register('icons', File.join(root, 'other'), owner: owner) },
  }.each do |change, apply|
    it "resolves again after #{change}" do
      expect(service.served_url?('/files/icons/a.png')).to be(true)
      apply.call(service, owner, @root)

      expect(service.served_url?('/files/icons/a.png')).to be(false)
    end
  end

  it 'resolves an accepted URL again once SERVED_URL_TTL has passed' do
    now = 100.0
    allow(Process).to receive(:clock_gettime).and_wrap_original do |original, *args|
      args == [Process::CLOCK_MONOTONIC] ? now : original.call(*args)
    end
    realpaths = counting_realpath
    service.served_url?('/files/icons/a.png')
    now += described_class::SERVED_URL_TTL - 0.1
    service.served_url?('/files/icons/a.png')
    expect(realpaths.call).to eq(1)

    now += 0.2
    service.served_url?('/files/icons/a.png')
    expect(realpaths.call).to eq(2)
  end

  it 'forgets every URL once SERVED_URL_LIMIT is reached' do
    stub_const("#{described_class}::SERVED_URL_LIMIT", 1)
    realpaths = counting_realpath
    service.served_url?('/files/icons/a.png')
    service.served_url?('/files/icons/b.png')
    service.served_url?('/files/icons/b.png')
    service.served_url?('/files/icons/a.png')

    expect(realpaths.call).to eq(3)
  end

  it 'leaves the server path uncached: resolve runs File.realpath every time' do
    expected = File.realpath(File.join(@root, 'icons', 'a.png'))
    service.served_url?('/files/icons/a.png')
    realpaths = counting_realpath
    3.times { expect(service.resolve('icons', 'a.png')&.first).to eq(expected) }

    expect(realpaths.call).to eq(3)
  end

  it 'can accept a symlink retargeted out of the root until SERVED_URL_TTL passes; the server refuses it' do
    Dir.mktmpdir('webui-outside') do |outside|
      File.binwrite(File.join(outside, 'x.png'), 'png')
      link = File.join(@root, 'icons', 'link.png')
      begin
        File.symlink(File.join(@root, 'icons', 'a.png'), link)
      rescue NotImplementedError, Errno::EACCES, Errno::EPERM => e
        skip "File.symlink is unavailable to this account (#{e.class}); needs the platform symlink privilege"
      end
      expect(service.served_url?('/files/icons/link.png')).to be(true)
      File.delete(link)
      File.symlink(File.join(outside, 'x.png'), link)

      expect(service.resolve('icons', 'link.png')).to be_nil
      expect(service.served_url?('/files/icons/link.png')).to be(true)
    end
  end

  describe 'in a render' do
    let(:registry) { Lich::WebUI::Registry.new }
    let(:runtime) { Lich::WebUI::Runtime.new(registry: registry, file_service: service) }
    let(:page) do
      registry.register(Lich::WebUI::Page.new(owner: owner, id: 'images', title: 'Images') do |ui|
        ui.stack { ui.image(src: '/files/icons/a.png', key: 'icon') }
      end)
    end

    it 'refuses an image deleted since the last render' do
      runtime.send(:validated_render, page)
      File.delete(File.join(@root, 'icons', 'a.png'))

      expect { runtime.send(:validated_render, page) }.to raise_error(Lich::WebUI::Error, /not a registered served file/)
    end

    it 'refuses an image whose route was removed since the last render' do
      runtime.send(:validated_render, page)
      service.unregister('icons', owner: owner)

      expect { runtime.send(:validated_render, page) }.to raise_error(Lich::WebUI::Error, /not a registered served file/)
    end
  end
end
