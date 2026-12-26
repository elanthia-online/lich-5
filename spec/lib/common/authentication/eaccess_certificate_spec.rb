# frozen_string_literal: true

# Runs EAccess.socket against a local TLS server, so the certificate checks
# are OpenSSL's own and not a mock of them. Like eaccess_spec.rb, this does not
# require spec_helper.

require 'rspec'
require 'fileutils'
require 'tmpdir'
require 'socket'
require 'openssl'

require_relative '../../../support/data_dir'

module Lich
  def self.log(_message)
    # no-op for tests
  end
end unless defined?(Lich)

require_relative '../../../support/account_stub'
require_relative '../../../../lib/common/authentication/eaccess'

RSpec.describe Lich::Common::Authentication::EAccess, 'certificate pinning' do
  def make_certificate(key:, name: '/O=Test Corp.', issuer: nil, issuer_key: key, not_before: Time.now - 3600)
    certificate = OpenSSL::X509::Certificate.new
    certificate.version = 2
    certificate.serial = OpenSSL::BN.rand(64)
    certificate.subject = OpenSSL::X509::Name.parse(issuer ? '/O=Test Leaf' : name)
    certificate.issuer = issuer ? issuer.subject : certificate.subject
    certificate.public_key = key.public_key
    certificate.not_before = not_before
    certificate.not_after = Time.now + 86_400
    unless issuer
      extensions = OpenSSL::X509::ExtensionFactory.new(certificate, certificate)
      certificate.add_extension(extensions.create_extension('basicConstraints', 'CA:TRUE', true))
    end
    certificate.sign(issuer_key, 'SHA256')
  end

  # Serves one connection and records what the client sent after the handshake.
  def with_server(certificate, key, chain: [])
    context = OpenSSL::SSL::SSLContext.new
    context.cert = certificate
    context.key = key
    context.extra_chain_cert = chain
    tcp = TCPServer.new('127.0.0.1', 0)
    received = Queue.new
    thread = Thread.new do
      client = tcp.accept
      ssl = OpenSSL::SSL::SSLSocket.new(client, context)
      ssl.accept
      received << ssl.gets
    rescue OpenSSL::SSL::SSLError, SystemCallError
      received << nil
    ensure
      client&.close
    end
    yield tcp.addr[1], received
  ensure
    tcp&.close
    thread&.join(5)
  end

  def connect(certificate, key, chain: [])
    with_server(certificate, key, chain: chain) do |port, received|
      ssl = described_class.socket('127.0.0.1', port)
      ssl.puts 'K'
      ssl.close
      received.pop(timeout: 5)
    end
  end

  let(:key) { OpenSSL::PKey::RSA.new(2048) }
  let(:other_key) { OpenSSL::PKey::RSA.new(2048) }
  let(:expected) { make_certificate(key: key) }
  let(:other) { make_certificate(key: other_key) }
  let(:data_dir) { Dir.mktmpdir }
  let(:pem_path) { File.join(data_dir, 'simu.pem') }
  let(:override_path) { File.join(data_dir, 'simu_override.pem') }
  let(:logged) { [] }

  before do
    allow(described_class).to receive(:pem).and_return(pem_path)
    allow(described_class).to receive(:override_pem).and_return(override_path)
    allow(Lich).to receive(:log) { |message| logged << message }
  end

  after { FileUtils.remove_entry(data_dir) }

  describe 'CERTIFICATE_PEM' do
    it "is Simutronics' certificate" do
      certificate = OpenSSL::X509::Certificate.new(described_class::CERTIFICATE_PEM)
      expect(described_class.fingerprint(certificate)).to eq(
        'SHA256 10:B7:37:E6:61:98:7D:15:BC:5C:82:45:E3:F8:B7:82:91:D4:1E:D8:AB:C7:66:72:EC:B0:2F:E7:8E:D0:21:8A'
      )
    end

    # Older versions compare simu.pem with peer_cert.to_s as strings.
    it 'is byte for byte what OpenSSL writes for that certificate' do
      expect(OpenSSL::X509::Certificate.new(described_class::CERTIFICATE_PEM).to_s).to eq(described_class::CERTIFICATE_PEM)
    end
  end

  describe '.write_pem' do
    it 'writes the built-in certificate when there is no simu.pem' do
      described_class.write_pem
      expect(File.read(pem_path)).to eq(described_class::CERTIFICATE_PEM)
      expect(logged).to be_empty
    end

    it 'leaves a correct simu.pem alone' do
      File.write(pem_path, described_class::CERTIFICATE_PEM)
      expect(File).not_to receive(:write)
      described_class.write_pem
    end

    it 'replaces a different certificate and logs its fingerprint' do
      File.write(pem_path, other.to_pem)
      described_class.write_pem
      expect(File.read(pem_path)).to eq(described_class::CERTIFICATE_PEM)
      expect(logged).to contain_exactly(include('replacing', described_class.fingerprint(other)))
    end

    it 'replaces a file that is not a certificate' do
      File.write(pem_path, '')
      described_class.write_pem
      expect(File.read(pem_path)).to eq(described_class::CERTIFICATE_PEM)
      expect(logged).to contain_exactly(include('no readable certificate'))
    end

    it 'logs a failed write instead of raising' do
      allow(File).to receive(:write).and_raise(Errno::EACCES)
      expect { described_class.write_pem }.not_to raise_error
      expect(logged).to contain_exactly(include('could not write'))
    end
  end

  describe '.socket' do
    before { stub_const("#{described_class}::CERTIFICATE_PEM", expected.to_pem) }

    it 'connects when the server presents the built-in certificate' do
      expect(connect(expected, key)).to eq("K\n")
    end

    it 'rejects a different certificate on the very first connection' do
      expect { connect(other, other_key) }.to raise_error(described_class::CertificateError) { |error|
        expect(error.message).to include("Presented: #{described_class.fingerprint(other)}")
        expect(error.message).to include("Trusted: #{described_class.fingerprint(expected)}")
      }
      expect(File.read(pem_path)).to eq(expected.to_pem)
      expect(logged).to contain_exactly(include("stage 'tls_handshake:main' failed", 'intercepting', override_path))
    end

    # Verification stops at the untrusted CA, before it reaches the leaf.
    it "names the server's own certificate when it also sends its CA" do
      ca_key = OpenSSL::PKey::RSA.new(2048)
      ca = make_certificate(key: ca_key, name: '/O=Other CA')
      leaf = make_certificate(key: other_key, issuer: ca, issuer_key: ca_key)
      expect { connect(leaf, other_key, chain: [ca]) }
        .to raise_error(described_class::CertificateError, /Presented: #{described_class.fingerprint(leaf)}/)
    end

    it 'does not trust a certificate left in simu.pem' do
      File.write(pem_path, other.to_pem)
      expect { connect(other, other_key) }.to raise_error(described_class::CertificateError)
    end

    it 'does not trust a wrong simu.pem that cannot be replaced' do
      File.write(pem_path, other.to_pem)
      allow(File).to receive(:write).with(pem_path, anything).and_raise(Errno::EACCES)
      expect { connect(other, other_key) }.to raise_error(described_class::CertificateError)
      expect(File.read(pem_path)).to eq(other.to_pem)
    end

    it 'connects despite a wrong certificate left in simu.pem' do
      File.write(pem_path, other.to_pem)
      expect(connect(expected, key)).to eq("K\n")
    end

    it 'rejects a re-issue with the same name and key' do
      expect { connect(make_certificate(key: key), key) }.to raise_error(described_class::CertificateError)
    end

    # Chain validation alone accepts this one.
    it "rejects a leaf signed with the built-in certificate's key" do
      leaf = make_certificate(key: other_key, issuer: expected, issuer_key: key)
      expect { connect(leaf, other_key) }.to raise_error(described_class::CertificateError)
    end

    it 'says why the expected certificate was rejected when the clock is wrong' do
      future = make_certificate(key: key, not_before: Time.now + 3600)
      stub_const("#{described_class}::CERTIFICATE_PEM", future.to_pem)
      expect { connect(future, key) }.to raise_error(described_class::CertificateError, /not yet valid/)
    end

    it 'leaves other handshake failures as they were' do
      tcp = TCPServer.new('127.0.0.1', 0)
      thread = Thread.new { tcp.accept.tap { |client| client.write("not TLS\r\n") }.close }
      expect { described_class.socket('127.0.0.1', tcp.addr[1]) }.to raise_error(StandardError) { |error|
        expect(error).not_to be_a(described_class::CertificateError)
      }
      expect(logged).to contain_exactly(include('TLS termination misconfiguration'))
    ensure
      thread&.join(5)
      tcp&.close
    end

    context 'with an override certificate' do
      it 'accepts the override and logs that it is trusted' do
        File.write(override_path, other.to_pem)
        expect(connect(other, other_key)).to eq("K\n")
        expect(logged).to contain_exactly(include('also trusting', described_class.fingerprint(other)))
      end

      it 'still accepts the built-in certificate' do
        File.write(override_path, other.to_pem)
        expect(connect(expected, key)).to eq("K\n")
      end

      it 'accepts an override that is not self-signed' do
        ca_key = OpenSSL::PKey::RSA.new(2048)
        leaf = make_certificate(key: other_key, issuer: make_certificate(key: ca_key, name: '/O=Other CA'), issuer_key: ca_key)
        File.write(override_path, leaf.to_pem)
        expect(connect(leaf, other_key)).to eq("K\n")
      end

      it 'ignores an unreadable override' do
        File.write(override_path, 'not a certificate')
        expect(connect(expected, key)).to eq("K\n")
        expect(logged).to contain_exactly(include('ignoring', override_path))
      end
    end
  end

  it 'makes a rejected certificate eligible for the web login fallback' do
    require_relative '../../../../lib/common/authentication/authenticator'
    expect(Lich::Common::Authentication.unreachable_error?(described_class::CertificateError.new('x'))).to be true
  end
end
