# frozen_string_literal: true

# NOTE: This spec intentionally does NOT require spec_helper.
# It tests EAccess authentication in isolation with minimal mocks to verify
# the SGE protocol handling works standalone without network dependencies.

require 'rspec'
require 'tmpdir'

# Mock dependencies before requiring the code
# Use Dir.tmpdir which always exists on all platforms
require_relative '../../../support/data_dir'

# Define Lich.log separately
module Lich
  def self.log(_message)
    # no-op for tests
  end
end unless defined?(Lich)

# Account module must be defined with separate guard
require_relative '../../../support/account_stub'

require_relative '../../../../lib/common/authentication/eaccess'

RSpec.describe Lich::Common::Authentication::EAccess do
  around do |example|
    account_state_accessors = %i[name game_code character subscription members]
    account_state = account_state_accessors.to_h { |accessor| [accessor, Lich::Common::Account.public_send(accessor)] }
    example.run
  ensure
    account_state&.each { |accessor, value| Lich::Common::Account.public_send("#{accessor}=", value) }
  end

  describe 'AuthenticationError' do
    it 'stores the error code' do
      error = described_class::AuthenticationError.new('REJECT')
      expect(error.error_code).to eq('REJECT')
    end

    it 'formats message with error code' do
      error = described_class::AuthenticationError.new('NORECORD')
      expect(error.message).to eq('Error(NORECORD)')
    end

    it 'is a StandardError subclass' do
      expect(described_class::AuthenticationError.superclass).to eq(StandardError)
    end
  end

  describe 'PACKET_SIZE' do
    it 'is defined as 8192' do
      expect(described_class::PACKET_SIZE).to eq(8192)
    end
  end

  describe '.pem' do
    it 'returns path to simu.pem in DATA_DIR' do
      expect(described_class.pem).to eq(File.join(DATA_DIR, 'simu.pem'))
    end
  end

  describe '.pem_exist?' do
    context 'when pem file exists' do
      before do
        allow(File).to receive(:exist?).with(described_class.pem).and_return(true)
      end

      it 'returns true' do
        expect(described_class.pem_exist?).to be true
      end
    end

    context 'when pem file does not exist' do
      before do
        allow(File).to receive(:exist?).with(described_class.pem).and_return(false)
      end

      it 'returns false' do
        expect(described_class.pem_exist?).to be false
      end
    end
  end

  describe 'CONNECT_TIMEOUT' do
    it 'is 5 seconds' do
      expect(described_class::CONNECT_TIMEOUT).to eq(5)
    end
  end

  describe '.stage' do
    before { allow(Lich).to receive(:log) }

    it 'returns the block value on success without logging' do
      result = described_class.stage('test_stage', probable_cause: 'n/a') { 42 }
      expect(result).to eq(42)
      expect(Lich).not_to have_received(:log)
    end

    it 'records the stage name on the current thread while the block runs' do
      recorded = nil
      described_class.stage('test_stage', probable_cause: 'n/a') do
        recorded = Thread.current[:eaccess_stage]
      end
      expect(recorded).to eq('test_stage')
    end

    it 'logs the stage name, duration, exception, and a fixed probable-cause hint, then re-raises' do
      expect {
        described_class.stage('test_stage', probable_cause: 'a fixed hint') { raise StandardError, 'boom' }
      }.to raise_error(StandardError, 'boom')

      expect(Lich).to have_received(:log)
        .with(/EAccess stage 'test_stage' failed after [\d.]+s \(StandardError: boom\) -- likely cause: a fixed hint/)
    end

    it 'derives the probable-cause hint from a callable, passing it the raised error' do
      classify = ->(e) { "classified: #{e.message}" }

      expect {
        described_class.stage('test_stage', probable_cause: classify) { raise StandardError, 'boom' }
      }.to raise_error(StandardError)

      expect(Lich).to have_received(:log).with(/likely cause: classified: boom/)
    end
  end

  describe '.classify_a_response_failure' do
    it 'classifies a known Simutronics rejection token as a normal, expected rejection' do
      %w[REJECT NORECORD INVALID PASSWORD].each do |token|
        error = described_class::AuthenticationError.new(token)
        expect(described_class.classify_a_response_failure(error)).to match(/recognized credential rejection \(#{token}\)/)
      end
    end

    it 'classifies an unrecognized error_code as a possible backend divergence' do
      error = described_class::AuthenticationError.new('')
      expect(described_class.classify_a_response_failure(error)).to match(/unrecognized\/malformed response/)
    end

    it 'classifies an error with no error_code at all as a possible backend divergence' do
      expect(described_class.classify_a_response_failure(StandardError.new('boom'))).to match(/unrecognized\/malformed response/)
    end
  end

  describe '.socket' do
    # A dropped SYN on 7910 (firewalled, no RST) previously hung on the OS
    # connect timeout (~75s) before TCPSocket.open ever raised. Socket.tcp's
    # connect_timeout: bounds just the TCP handshake to CONNECT_TIMEOUT --
    # verified here by making the connect itself fail immediately and
    # asserting the timeout kwarg was passed and the error propagates
    # normally (no cleartext fallback, no swallowing).
    it 'bounds the TCP connect with CONNECT_TIMEOUT instead of an unbounded TCPSocket.open' do
      allow(described_class).to receive(:pem_exist?).and_return(true)
      expect(Socket).to receive(:tcp)
        .with('eaccess.play.net', 7910, connect_timeout: described_class::CONNECT_TIMEOUT)
        .and_raise(Errno::ETIMEDOUT)

      expect { described_class.socket }.to raise_error(Errno::ETIMEDOUT)
    end
  end

  describe '.download_pem' do
    it 'bounds the TCP connect with CONNECT_TIMEOUT instead of an unbounded TCPSocket.new' do
      expect(Socket).to receive(:tcp)
        .with('eaccess.play.net', 7910, connect_timeout: described_class::CONNECT_TIMEOUT)
        .and_raise(Errno::ETIMEDOUT)

      expect { described_class.download_pem }.to raise_error(Errno::ETIMEDOUT)
    end
  end

  describe '.auth' do
    # Note: The auth method involves complex network operations (SSL sockets, protocol exchange)
    # and is better tested via integration tests. Unit testing it requires extensive mocking
    # that becomes fragile when multiple specs share the same process.
    #
    # The key behaviors tested elsewhere:
    # - AuthenticationError is tested above
    # - authenticate wrapper is tested in authenticator_spec.rb
    # - Account state setting happens at the start of auth before any network ops

    it 'requires password and account parameters' do
      expect(described_class.method(:auth).parameters).to include([:keyreq, :password])
      expect(described_class.method(:auth).parameters).to include([:keyreq, :account])
    end

    it 'has optional character and game_code parameters' do
      params = described_class.method(:auth).parameters
      expect(params).to include([:key, :character])
      expect(params).to include([:key, :game_code])
    end

    it 'has optional legacy parameter' do
      params = described_class.method(:auth).parameters
      expect(params).to include([:key, :legacy])
    end

    it 'has optional generator parameter' do
      params = described_class.method(:auth).parameters
      expect(params).to include([:key, :generator])
    end
  end

  describe 'NEW_CHARACTER_CODE' do
    it 'equals "0"' do
      expect(described_class::NEW_CHARACTER_CODE).to eq('0')
    end
  end

  describe '.resolve_char_code' do
    let(:c_response) { "C\t2\t16\t1\t1\tW_ACCT_W002\tGrimaldo\tW_ACCT_W003\tIdavoll" }

    context 'when a character is literally named "New"' do
      # Regression guard: "New" must resolve to its real character code, not the
      # generator code. Generator entry is now driven by explicit intent, not by
      # the character name, so an existing character named "New" is never hijacked.
      let(:c_response_with_new) { "C\t2\t16\t1\t1\tW_ACCT_W002\tGrimaldo\tW_ACCT_W004\tNew" }

      it 'returns the real character code, not the generator code' do
        result = described_class.resolve_char_code(c_response_with_new, 'New')
        expect(result).to eq('W_ACCT_W004')
      end
    end

    context 'when the character name contains a caret' do
      # Negated-class regression: the second field must be captured in full even
      # when it contains a caret. The class is [^\t\n], not [^\t^\n].
      let(:c_response_with_caret) { "C\t1\t16\t1\t1\tW_ACCT_W005\tFoo^Bar" }

      it 'captures the full name and resolves the code' do
        result = described_class.resolve_char_code(c_response_with_caret, 'Foo^Bar')
        expect(result).to eq('W_ACCT_W005')
      end
    end

    context 'when character is a normal name' do
      it 'returns the matching character code' do
        result = described_class.resolve_char_code(c_response, 'Grimaldo')
        expect(result).to eq('W_ACCT_W002')
      end

      it 'returns the correct code for the second character' do
        result = described_class.resolve_char_code(c_response, 'Idavoll')
        expect(result).to eq('W_ACCT_W003')
      end
    end

    context 'when character is not found' do
      it 'raises AuthenticationError with CHARACTER_NOT_FOUND' do
        expect {
          described_class.resolve_char_code(c_response, 'NonExistent')
        }.to raise_error(described_class::AuthenticationError, /CHARACTER_NOT_FOUND/)
      end
    end

    context 'when character is nil' do
      it 'raises AuthenticationError with CHARACTER_NOT_FOUND' do
        expect {
          described_class.resolve_char_code(c_response, nil)
        }.to raise_error(described_class::AuthenticationError, /CHARACTER_NOT_FOUND/)
      end
    end

    context 'when the instance has no characters (reply ends after the counts)' do
      # Before #2556 the header was left in place and read as pairs:
      # "C\t0\t1\t1\t1" gave "C" -> "0" and "1" -> "1", so asking for "0" or
      # "1" resolved to a code made from the header.
      %w[0 1].each do |name|
        it "raises CHARACTER_NOT_FOUND for #{name.inspect}" do
          expect {
            described_class.resolve_char_code("C\t0\t1\t1\t1", name)
          }.to raise_error(described_class::AuthenticationError, /CHARACTER_NOT_FOUND/)
        end
      end
    end
  end

  describe '.parse_character_entries' do
    # Empty-instance shapes recorded live against eaccess.play.net (#2556):
    # no trailing tab, no newline.
    ["C\t0\t1\t0\t1", "C\t0\t1\t1\t1", "C\t0\t100\t0\t1", "C\t0\t16\t1\t1"].each do |reply|
      it "returns no entries for the empty reply #{reply.inspect}" do
        expect(described_class.parse_character_entries(reply)).to eq([])
      end
    end

    it 'returns no entries for an empty reply that ends with a newline' do
      expect(described_class.parse_character_entries("C\t0\t0\t0\t0\n")).to eq([])
    end

    it 'returns the pair from a one-character reply with no trailing newline' do
      expect(described_class.parse_character_entries("C\t1\t100\t0\t1\tW_ACCT_W002\tGrimaldo"))
        .to eq([%w[W_ACCT_W002 Grimaldo]])
    end

    it 'returns every pair, in server order, from a reply that ends with a newline' do
      expect(described_class.parse_character_entries("C\t2\t16\t1\t1\tW_ACCT_W002\tGrimaldo\tW_ACCT_W003\tIdavoll\n"))
        .to eq([%w[W_ACCT_W002 Grimaldo], %w[W_ACCT_W003 Idavoll]])
    end

    # A read cut off inside the header holds no characters; its counts must not
    # be read as code/name pairs ("C\t2\t16" used to give [["C", "2"]]).
    it 'returns no entries for a reply cut off anywhere inside its header' do
      header = "C\t2\t16\t1\t1"
      (1..header.size).each do |cut|
        expect(described_class.parse_character_entries(header[0, cut])).to eq([]), "cut at #{cut}: #{header[0, cut].inspect}"
      end
    end
  end

  describe '.auth legacy enumeration' do
    let(:conn) { instance_double('SSLSocket') }

    before do
      allow(described_class).to receive(:socket).and_return(conn)
      allow(described_class).to receive(:verify_pem)
      allow(conn).to receive(:puts)
      allow(conn).to receive(:close)
      allow(conn).to receive(:closed?).and_return(false)
    end

    # The account from the live run in #2556: subscribed to DR, DRT and GST with
    # no characters there, one character on GSF, and not subscribed to GS3.
    it 'returns only real characters when some subscribed instances have none' do
      instance = ->(code, c_reply) { ["N\t#{code}\tSTORM\n", "F\tNORMAL\n", "G\t#{code}\tNORMAL\t0\t\n", "P\t#{code}\t1495\n", c_reply] }
      allow(described_class).to receive(:read).and_return(
        'ABCDEFGHIJKLMNOPQRSTUVWXYZ012345',
        "A\tACCT\tKEY\tSESSIONKEY\tHolder\n",
        "M\tDR\tDragonRealms\tDRT\tDragonRealms Prime Test\tGS3\tGemStone IV\tGSF\tGemStone IV Shattered\tGST\tGemStone IV Prime Test\n",
        *instance.call('DR', "C\t0\t1\t0\t1"),
        *instance.call('DRT', "C\t0\t1\t1\t1"),
        "N\tGS3\tSTORM\n", "F\tNEW_TO_GAME\n",
        *instance.call('GSF', "C\t1\t100\t0\t1\tW_ACCT_W002\tGrimaldo"),
        *instance.call('GST', "C\t0\t100\t0\t1")
      )

      result = described_class.auth(account: 'ACCT', password: 'pass', legacy: true)

      expect(result).to eq([
                             { game_code: 'GSF', game_name: 'GemStone IV Shattered', char_code: 'W_ACCT_W002', char_name: 'Grimaldo' }
                           ])
      # Instances with no characters are still listed, so --prune can clear them;
      # GS3 (not subscribed) was never asked.
      expect(result).to be_a(described_class::LegacyCharacterList)
      expect(result.enumerated_game_codes).to eq(%w[DR DRT GSF GST])
    end

    it 'does not count an instance as listed when its C reply is not a character list' do
      allow(described_class).to receive(:read).and_return(
        'ABCDEFGHIJKLMNOPQRSTUVWXYZ012345',
        "A\tACCT\tKEY\tSESSIONKEY\tHolder\n",
        "M\tDR\tDragonRealms\tDRF\tDragonRealms Fallen\n",
        "N\tDR\tSTORM\n", "F\tNORMAL\n", "G\tDR\tNORMAL\t0\t\n", "P\tDR\t1495\n", "PROBLEM\n",
        "N\tDRF\tSTORM\n", "F\tNORMAL\n", "G\tDRF\tNORMAL\t0\t\n", "P\tDRF\t1495\n", "C\t1\t1\t0\t0\tW_ACCT_W009\tFallen"
      )

      result = described_class.auth(account: 'ACCT', password: 'pass', legacy: true)

      expect(result.enumerated_game_codes).to eq(%w[DRF])
      expect(result.map { |char| char[:char_name] }).to eq(%w[Fallen])
    end

    # EAccess.read takes one sysread, so a C reply split across reads arrives with
    # its header but without its last pairs.
    it 'does not count an instance as listed when its C reply has fewer pairs than its count' do
      allow(described_class).to receive(:read).and_return(
        'ABCDEFGHIJKLMNOPQRSTUVWXYZ012345',
        "A\tACCT\tKEY\tSESSIONKEY\tHolder\n",
        "M\tDR\tDragonRealms\tDRF\tDragonRealms Fallen\n",
        "N\tDR\tSTORM\n", "F\tNORMAL\n", "G\tDR\tNORMAL\t0\t\n", "P\tDR\t1495\n", "C\t2\t16\t1\t1\tW_ACCT_W010\tAlpha",
        "N\tDRF\tSTORM\n", "F\tNORMAL\n", "G\tDRF\tNORMAL\t0\t\n", "P\tDRF\t1495\n",
        "C\t2\t1\t0\t0\tW_ACCT_W011\tFallen\tW_ACCT_W012\tRisen\n"
      )

      result = described_class.auth(account: 'ACCT', password: 'pass', legacy: true)

      expect(result.enumerated_game_codes).to eq(%w[DRF])
      expect(result.incomplete_game_codes).to eq(%w[DR])
      # The characters that did arrive are still returned, so they can be added.
      expect(result.map { |char| char[:char_name] }).to eq(%w[Alpha Fallen Risen])
    end

    it 'returns no characters and counts the instance as incomplete when its C reply ends inside the header' do
      allow(described_class).to receive(:read).and_return(
        'ABCDEFGHIJKLMNOPQRSTUVWXYZ012345',
        "A\tACCT\tKEY\tSESSIONKEY\tHolder\n",
        "M\tDR\tDragonRealms\n",
        "N\tDR\tSTORM\n", "F\tNORMAL\n", "G\tDR\tNORMAL\t0\t\n", "P\tDR\t1495\n", "C\t2\t16"
      )

      result = described_class.auth(account: 'ACCT', password: 'pass', legacy: true)

      expect(result).to eq([])
      expect(result.enumerated_game_codes).to eq([])
      expect(result.incomplete_game_codes).to eq(%w[DR])
    end
  end

  describe '.character_count_matches?' do
    def matches?(reply)
      described_class.character_count_matches?(reply, described_class.parse_character_entries(reply))
    end

    it 'is true when the pairs match the count, including an empty instance' do
      expect(matches?("C\t0\t1\t0\t1")).to be(true)
      expect(matches?("C\t1\t100\t0\t1\tW_ACCT_W002\tGrimaldo")).to be(true)
      expect(matches?("C\t2\t16\t1\t1\tW_ACCT_W010\tAlpha\tW_ACCT_W013\tBeta\n")).to be(true)
    end

    it 'is false when the pairs and the count differ' do
      expect(matches?("C\t2\t16\t1\t1\tW_ACCT_W010\tAlpha")).to be(false)
      expect(matches?("C\t0\t16\t1\t1\tW_ACCT_W010\tAlpha")).to be(false)
    end

    it 'is false when the reply ends inside its header' do
      expect(matches?("C")).to be(false)
      expect(matches?("C\t2\t16")).to be(false)
      expect(matches?("C\t2\t16\t1\t")).to be(false)
    end

    it 'is nil when the reply has no C header' do
      expect(matches?("PROBLEM\n")).to be_nil
    end
  end

  describe 'LegacyCharacterList' do
    it 'behaves as an Array of character hashes for existing callers' do
      list = described_class::LegacyCharacterList.new(%w[DR])
      list.push({ char_name: 'Grimaldo' })

      expect(list).to be_a(Array)
      expect(list).to eq([{ char_name: 'Grimaldo' }])
      expect(list.enumerated_game_codes).to eq(%w[DR])
    end

    it 'starts with no enumerated or incomplete instances by default' do
      expect(described_class::LegacyCharacterList.new.enumerated_game_codes).to eq([])
      expect(described_class::LegacyCharacterList.new.incomplete_game_codes).to eq([])
    end
  end

  describe '.auth protocol guards' do
    # These exercise the full protocol exchange with the socket and read steps
    # stubbed, to cover the entitlement-tolerance behavior of the generator path.
    let(:conn) { instance_double('SSLSocket') }
    let(:hashkey) { 'ABCDEFGHIJKLMNOPQRSTUVWXYZ012345' }

    before do
      allow(described_class).to receive(:socket).and_return(conn)
      allow(described_class).to receive(:verify_pem)
      allow(conn).to receive(:puts)
      allow(conn).to receive(:close)
      allow(conn).to receive(:closed?).and_return(false)
    end

    # Scripts the read responses for one full A -> M -> F -> G -> P -> C -> L pass.
    def stub_protocol(f_response:, l_response:, c_response: "C\t0\t0\t0\t0\n", g_tier: 'TRIAL')
      allow(described_class).to receive(:read).and_return(
        hashkey,                                # K
        "A\tACCT\tKEY\tSESSIONKEY\tHolder\n",   # A
        "M\tDR\tDragonRealms\n",                # M
        f_response,                             # F
        "G\tDragonRealms\t#{g_tier}\t31\t\n",   # G
        "P\tDR\t1495\n",                        # P
        c_response,                             # C
        l_response                              # L
      )
    end

    context 'on the generator path when F returns NEW_TO_GAME' do
      it 'tolerates NEW_TO_GAME and returns launch info when the server grants entry' do
        stub_protocol(
          f_response: "F\tNEW_TO_GAME\n",
          l_response: "L\tOK\tGAMEHOST=dr.simutronics.net\tGAMEPORT=11124\tKEY=abc\n"
        )

        result = described_class.auth(account: 'ACCT', password: 'pass', game_code: 'DRX', generator: true)

        expect(result['gamehost']).to eq('dr.simutronics.net')
        expect(result['gameport']).to eq('11124')
      end

      it 'sends the generator character code 0 on the L command' do
        stub_protocol(f_response: "F\tNEW_TO_GAME\n", l_response: "L\tOK\tKEY=abc\n")

        expect(conn).to receive(:puts).with("L\t0\tSTORM\n")

        described_class.auth(account: 'ACCT', password: 'pass', game_code: 'DRX', generator: true)
      end
    end

    context 'on the normal (non-generator) path when F returns NEW_TO_GAME' do
      it 'still raises (entitlement tolerance is generator-only)' do
        stub_protocol(f_response: "F\tNEW_TO_GAME\n", l_response: "L\tOK\tKEY=abc\n")

        expect {
          described_class.auth(account: 'ACCT', password: 'pass', character: 'X', game_code: 'DRX')
        }.to raise_error(StandardError, /NEW_TO_GAME/)
      end
    end

    context 'when the K response is empty' do
      it 'raises MALFORMED_K_RESPONSE at the k_response stage instead of silently hashing garbage password bytes' do
        allow(Lich).to receive(:log)
        allow(described_class).to receive(:read).and_return('')

        expect {
          described_class.auth(account: 'ACCT', password: 'pass', character: 'X', game_code: 'DR')
        }.to raise_error(described_class::AuthenticationError, /MALFORMED_K_RESPONSE/)
        expect(Lich).to have_received(:log).with(/EAccess stage 'k_response' failed/)
      end
    end

    context 'when the server refuses generator entry with L PROBLEM' do
      # Unsubscribed Fallen/Shattered: F is NEW_TO_GAME and the server returns
      # "L\tPROBLEM\t1" because the account is not entitled to create there.
      it 'raises GENERATOR_NOT_AVAILABLE instead of parsing a garbage launch payload' do
        stub_protocol(f_response: "F\tNEW_TO_GAME\n", l_response: "L\tPROBLEM\t1\n", g_tier: 'UNKNOWN')

        expect {
          described_class.auth(account: 'ACCT', password: 'pass', game_code: 'GSF', generator: true)
        }.to raise_error(described_class::AuthenticationError, /GENERATOR_NOT_AVAILABLE/)
      end
    end

    context 'on the normal path when L returns PROBLEM' do
      it 'raises instead of accepting the PROBLEM line as success' do
        stub_protocol(
          f_response: "F\tPREMIUM\n",
          c_response: "C\t1\t16\t1\t1\tW_ACCT_W002\tGrimaldo\n",
          l_response: "L\tPROBLEM\t1\n",
          g_tier: 'PREMIUM'
        )

        expect {
          described_class.auth(account: 'ACCT', password: 'pass', character: 'Grimaldo', game_code: 'DR')
        }.to raise_error(StandardError, /PROBLEM/)
      end
    end
  end

  describe '.auth_with_timeout' do
    it 'returns the result when auth succeeds' do
      allow(described_class).to receive(:auth).and_return({ 'key' => 'abc' })

      result = described_class.auth_with_timeout(timeout: 1, account: 'ACCT', password: 'pass')

      expect(result).to eq({ 'key' => 'abc' })
    end

    it 'raises when auth does not finish within the timeout' do
      allow(described_class).to receive(:auth) { sleep 5 } # hangs past the timeout, e.g. an unresponsive SGE backend

      expect {
        described_class.auth_with_timeout(timeout: 0.3, account: 'ACCT', password: 'pass')
      }.to raise_error(/timed out/)
    end

    it 're-raises whatever auth raises' do
      allow(described_class).to receive(:auth).and_raise(described_class::AuthenticationError.new('REJECT'))

      expect {
        described_class.auth_with_timeout(timeout: 1, account: 'ACCT', password: 'pass')
      }.to raise_error(described_class::AuthenticationError, /REJECT/)
    end

    it 'logs which stage was in flight when the watchdog kills a hung attempt' do
      # timeout: 0.01 was flaky -- the spawned auth_thread isn't guaranteed to
      # get scheduled and execute the stage-marker assignment within a 10ms
      # window under CI load, which would make this observe "connect
      # (pre-stage)" instead of "k_response". 0.05s against a 0.2s stub sleep
      # gives real margin without meaningfully slowing the suite. (A
      # Queue-based rendezvous was considered instead, but risks a genuine
      # test hang if the watchdog's Thread#kill lands between the
      # stage-marker assignment and the queue push -- a timing margin has no
      # such failure mode.)
      allow(Lich).to receive(:log)
      allow(described_class).to receive(:auth) do
        Thread.current[:eaccess_stage] = 'k_response'
        sleep 0.2
      end

      expect {
        described_class.auth_with_timeout(timeout: 0.05, account: 'A', password: 'p')
      }.to raise_error(/timed out authenticating with EAccess/)

      expect(Lich).to have_received(:log).with(/timed out after 0.05s while in stage 'k_response'/)
    end

    it "reports 'connect (pre-stage)' when the watchdog fires before any stage was entered" do
      allow(Lich).to receive(:log)
      allow(described_class).to receive(:auth) { sleep 0.2 }

      expect {
        described_class.auth_with_timeout(timeout: 0.01, account: 'A', password: 'p')
      }.to raise_error(/timed out authenticating with EAccess/)

      expect(Lich).to have_received(:log).with(/timed out after 0.01s while in stage 'connect \(pre-stage\)'/)
    end
  end
end
