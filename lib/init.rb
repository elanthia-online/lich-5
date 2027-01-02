# Lich5 carveout for init_db

#
# Report an error if Lich 4.4 data is found
#
if File.exist?("#{DATA_DIR}/lich.sav")
  Lich.log "error: Archaic Lich 4.4 configuration found: Please remove #{DATA_DIR}/lich.sav"
  Lich.msgbox(message: "error: Archaic Lich 4.4 configuration found: Please remove #{DATA_DIR}/lich.sav", icon: :error)
  exit
end

require_relative 'wine'

begin
  # stupid workaround for Windows
  # seems to avoid a 10 second lag when starting lnet, without adding a 10 second lag at startup
  require 'openssl'
  OpenSSL::PKey::RSA.new(512)
rescue LoadError
  nil # not required for basic Lich; however, lnet and repository scripts will fail without openssl
rescue
  nil
end

# The Lich 4 Win32 module, kept until a later release so that private
# scripts which call it keep working; each call logs a deprecation (issue
# #2388).
require_relative 'common/legacy_win32' if Lich.windows?

begin
  require 'sqlite3'
rescue LoadError => sqlite_load_error
  # --bypass-gemcheck: report the load failure as it is, without a repair.
  raise if Lich::GemCheck.bypass_requested?

  # sqlite3 is a required dependency. It is restored only from an approved,
  # hash-verified Ruby4Lich5 manifest unit; this never falls back to `gem
  # install` or a user GEM_HOME.
  unless Lich::GemCheck.self_healing_supported?
    Lich::GemCheck.alert(missing: ['sqlite3'], groups: [:default], error: sqlite_load_error)
    exit 1
  end

  result = Lich::GemCheck.recover_with_consent!(['sqlite3'], force: true, groups: [:default])
  if result.nil?
    exit 1
  elsif result.restart_required
    Lich::GemCheck.exit_after_scheduled_repair!
  elsif result.success?
    begin
      require 'sqlite3'
    rescue LoadError => e
      Lich::GemCheck.alert(missing: ['sqlite3'], groups: [:default], error: e)
      exit 1
    end
  else
    Lich::GemCheck.alert(
      missing: ['sqlite3'], groups: [:default], error: Lich::GemCheck.recovery_error(result)
    )
    exit 1
  end
end

unless File.exist?(LICH_DIR)
  begin
    Dir.mkdir(LICH_DIR)
  rescue
    message = "An error occured while attempting to create directory #{LICH_DIR}\n\n"
    if not File.exist?(LICH_DIR.sub(/[\\\/]$/, '').slice(/^.+[\\\/]/).chop)
      message.concat "This was likely because the parent directory (#{LICH_DIR.sub(/[\\\/]$/, '').slice(/^.+[\\\/]/).chop}) doesn't exist."
    elsif Lich.windows? and (LICH_DIR !~ /^[A-Za-z]:[\\\/](Users|Documents and Settings)(?:[\\\/]|$)/i)
      message.concat "This was likely because Lich doesn't have permission to create files and folders here.  It is recommended to put Lich in your Documents folder."
    else
      message.concat $!.to_s
    end
    Lich.msgbox(:message => message, :icon => :error)
    exit
  end
end

Dir.chdir(LICH_DIR)

unless File.exist?(TEMP_DIR)
  begin
    Dir.mkdir(TEMP_DIR)
  rescue
    message = "An error occured while attempting to create directory #{TEMP_DIR}\n\n"
    if not File.exist?(TEMP_DIR.sub(/[\\\/]$/, '').slice(/^.+[\\\/]/).chop)
      message.concat "This was likely because the parent directory (#{TEMP_DIR.sub(/[\\\/]$/, '').slice(/^.+[\\\/]/).chop}) doesn't exist."
    elsif Lich.windows? and (TEMP_DIR !~ /^[A-Za-z]:[\\\/](Users|Documents and Settings)(?:[\\\/]|$)/i)
      message.concat "This was likely because Lich doesn't have permission to create files and folders here.  It is recommended to put Lich in your Documents folder."
    else
      message.concat $!.to_s
    end
    Lich.msgbox(:message => message, :icon => :error)
    exit
  end
end

begin
  debug_filename = "#{TEMP_DIR}/debug-#{Time.now.strftime("%Y-%m-%d-%H-%M-%S-%L")}.log"
  $stderr = File.open(debug_filename, 'w')
rescue
  message = "An error occured while attempting to create file #{debug_filename}\n\n"
  if Lich.windows? and (TEMP_DIR !~ /^[A-Za-z]:[\\\/](Users|Documents and Settings)(?:[\\\/]|$)/i)
    message.concat "This was likely because Lich doesn't have permission to create files and folders here.  It is recommended to put Lich in your Documents folder."
  else
    message.concat $!.to_s
  end
  Lich.msgbox(:message => message, :icon => :error)
  exit
end

$stderr.sync = true
Lich.log "info: Lich #{LICH_VERSION}"
Lich.log "info: Branch - #{LICH_BRANCH}" if defined?(LICH_BRANCH)
Lich.log "info: Repo - #{LICH_BRANCH_REPO}" if defined?(LICH_BRANCH_REPO)
Lich.log "info: Ruby #{RUBY_VERSION}"
Lich.log "info: #{RUBY_PLATFORM}"
# GemCheck ran before this log existed; record what it noted on a start
# that continued.
Lich::GemCheck.flush_startup_notes { |message| Lich.log(message) }

unless File.exist?(DATA_DIR)
  begin
    Dir.mkdir(DATA_DIR)
  rescue
    Lich.log "error: #{$!}\n\t#{$!.backtrace.join("\n\t")}"
    Lich.msgbox(:message => "An error occured while attempting to create directory #{DATA_DIR}\n\n#{$!}", :icon => :error)
    exit
  end
end
unless File.exist?(SCRIPT_DIR)
  begin
    Dir.mkdir(SCRIPT_DIR)
  rescue
    Lich.log "error: #{$!}\n\t#{$!.backtrace.join("\n\t")}"
    Lich.msgbox(:message => "An error occured while attempting to create directory #{SCRIPT_DIR}\n\n#{$!}", :icon => :error)
    exit
  end
end
unless File.exist?("#{SCRIPT_DIR}/custom")
  begin
    Dir.mkdir("#{SCRIPT_DIR}/custom")
  rescue
    Lich.log "error: #{$!}\n\t#{$!.backtrace.join("\n\t")}"
    Lich.msgbox(:message => "An error occured while attempting to create directory #{SCRIPT_DIR}/custom\n\n#{$!}", :icon => :error)
    exit
  end
end
unless File.exist?(MAP_DIR)
  begin
    Dir.mkdir(MAP_DIR)
  rescue
    Lich.log "error: #{$!}\n\t#{$!.backtrace.join("\n\t")}"
    Lich.msgbox(:message => "An error occured while attempting to create directory #{MAP_DIR}\n\n#{$!}", :icon => :error)
    exit
  end
end
unless File.exist?(LOG_DIR)
  begin
    Dir.mkdir(LOG_DIR)
  rescue
    Lich.log "error: #{$!}\n\t#{$!.backtrace.join("\n\t")}"
    Lich.msgbox(:message => "An error occured while attempting to create directory #{LOG_DIR}\n\n#{$!}", :icon => :error)
    exit
  end
end
unless File.exist?(BACKUP_DIR)
  begin
    Dir.mkdir(BACKUP_DIR)
  rescue
    Lich.log "error: #{$!}\n\t#{$!.backtrace.join("\n\t")}"
    Lich.msgbox(:message => "An error occured while attempting to create directory #{BACKUP_DIR}\n\n#{$!}", :icon => :error)
    exit
  end
end

Lich.init_db

Lich.cleanup_debug_logs(TEMP_DIR)

# todo: deprecate / remove for Ruby 3.2.1?
if (RUBY_VERSION =~ /^2\.[012]\./)
  begin
    did_trusted_defaults = Lich.db.get_first_value("SELECT value FROM lich_settings WHERE name='did_trusted_defaults';")
  rescue SQLite3::BusyException
    sleep 0.1
    retry
  end
  if did_trusted_defaults.nil?
    Script.trust('repository')
    Script.trust('lnet')
    Script.trust('narost')
    begin
      Lich.db.execute("INSERT INTO lich_settings(name,value) VALUES('did_trusted_defaults', 'yes');")
    rescue SQLite3::BusyException
      sleep 0.1
      retry
    end
  end
end
