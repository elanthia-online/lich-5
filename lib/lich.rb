require 'time'
require_relative 'common/sqlite_connection'
module Lich
  # --- Minimal DB maintenance helpers (simple + safe) ---
  # Stores last maintenance timestamp and summary in lich_settings.
  # Uses an advisory OS file lock so only one Lich instance attempts VACUUM.
  def Lich.db_maint_lock_path
    File.join(DATA_DIR, 'lich.db3.maint.lock')
  end

  def Lich.db_maint_last_at
    ts = nil
    begin
      ts = Lich.db.get_first_value("SELECT value FROM lich_settings WHERE name='db_maint_last_at';")
    rescue SQLite3::BusyException
      sleep 0.1
      retry
    rescue => e
      Lich.log "db_maint_last_at error: #{e}"
    end
    ts
  end

  def Lich.db_maint_set!(iso_utc, note = '')
    begin
      Lich.db.execute("CREATE TABLE IF NOT EXISTS lich_settings (name TEXT NOT NULL, value TEXT, PRIMARY KEY(name));")
      Lich.db.execute("INSERT OR REPLACE INTO lich_settings(name, value) VALUES('db_maint_last_at', ?);", [iso_utc])
      Lich.db.execute("INSERT OR REPLACE INTO lich_settings(name, value) VALUES('db_maint_last_note', ?);", [note.to_s.encode('UTF-8')])
    rescue SQLite3::BusyException
      sleep 0.1
      retry
    rescue => e
      Lich.log "db_maint_set! error: #{e}"
    end
  end

  def Lich.db_maint_due?(months = 6)
    last = Lich.db_maint_last_at
    return true if last.nil? || last.empty?
    begin
      cutoff = Time.now.utc - (months * 30 * 24 * 60 * 60)
      last_t = Time.parse(last) rescue nil
      return true if last_t.nil?
      last_t < cutoff
    rescue => e
      Lich.log "db_maint_due? parse error: #{e}"
      true
    end
  end

  # Try VACUUM if due. If the DB is busy (another process), skip and try next run.
  def Lich.db_vacuum_if_due!(months: 6, lock_timeout_s: 0.5)
    return :skipped_recent unless Lich.db_maint_due?(months)

    lock_path = Lich.db_maint_lock_path
    File.open(lock_path, File::RDWR | File::CREAT, 0o644) do |f|
      start = Time.now
      got = false
      begin
        got = f.flock(File::LOCK_EX | File::LOCK_NB)
      rescue => e
        Lich.log "db_maint flock error: #{e}"
      end
      unless got
        while (Time.now - start) < lock_timeout_s && !got
          sleep 0.1
          begin
            got = f.flock(File::LOCK_EX | File::LOCK_NB)
          rescue SystemCallError, IOError
            # Transient error acquiring lock on some filesystems; back off and retry.
            sleep 0.05
          end
        end
      end
      return :skipped_lock_held unless got

      begin
        page_count_before     = Lich.db.get_first_value('PRAGMA page_count;').to_i
        freelist_count_before = Lich.db.get_first_value('PRAGMA freelist_count;').to_i
      rescue SQLite3::BusyException
        Lich.log "db_maint: busy reading stats; skipping"
        return :skipped_busy
      end

      begin
        mode = Lich.db.get_first_value('PRAGMA journal_mode;')
        if mode && mode.to_s.strip.upcase == 'WAL'
          Lich.db.execute('PRAGMA wal_checkpoint(TRUNCATE);')
        end
      rescue SQLite3::SQLException => e
        Lich.log "db_maint: checkpoint skipped (#{e.class}: #{e.message})"
      end

      begin
        Lich.db.execute('VACUUM;')
      rescue SQLite3::BusyException => e
        Lich.log "db_maint: VACUUM busy; skipping (#{e.message})"
        return :skipped_busy
      rescue => e
        Lich.log "db_maint: VACUUM error: #{e}"
        return :error
      end

      page_count_after     = Lich.db.get_first_value('PRAGMA page_count;').to_i rescue 0
      freelist_count_after = Lich.db.get_first_value('PRAGMA freelist_count;').to_i rescue 0
      note = "VACUUM ok pages #{page_count_before}->#{page_count_after}, free #{freelist_count_before}->#{freelist_count_after}"
      Lich.db_maint_set!(Time.now.utc.iso8601, note)
      :vacuum_ok
    end
  end

  @@hosts_file           = nil
  @@lich_db              = nil
  @@last_warn_deprecated = 0
  @@deprecated_log       = []

  @@db_mutex ||= Mutex.new
  @display_settings_mutex ||= Mutex.new
  @max_debug_logs_mutex ||= Mutex.new

  # Display caches are reset on reload, like the former individual fields.
  @display_settings_cache = {}
  @display_read_retry_at = nil
  @display_uid_retry_at = nil

  # settings
  @@keep_fe_string       = nil # boolean
  @@track_autosort_state = nil # boolean
  @@track_dark_mode      = nil # boolean
  @@track_layout_state   = nil # boolean
  @@track_persistent_launcher_mode = nil # boolean
  @@debug_messaging = nil # boolean
  @@max_debug_logs  = nil # integer

  def self.db_mutex
    @@db_mutex
  end

  def self.mutex_lock
    begin
      self.db_mutex.lock unless self.db_mutex.owned?
    rescue StandardError
      respond "--- Lich: error: Lich.mutex_lock: #{$!}"
      Lich.log "error: Lich.mutex_lock: #{$!}\n\t#{$!.backtrace.join("\n\t")}"
    end
  end

  def self.mutex_unlock
    begin
      self.db_mutex.unlock if self.db_mutex.owned?
    rescue StandardError
      respond "--- Lich: error: Lich.mutex_unlock: #{$!}"
      Lich.log "error: Lich.mutex_unlock: #{$!}\n\t#{$!.backtrace.join("\n\t")}"
    end
  end

  def Lich.method_missing(arg1, arg2 = '')
    if (Time.now.to_i - @@last_warn_deprecated) > 300
      respond "--- warning: Lich.* variables will stop working in a future version of Lich.  Use Vars.* (offending script: #{Script.current.name || 'unknown'})"
      @@last_warn_deprecated = Time.now.to_i
    end
    Vars.method_missing(arg1, arg2)
  end

  def Lich.seek(fe)
    if defined?(Lich::Common::FrontendLocator)
      return Lich::Common::FrontendLocator.compatibility_location(fe)
    end

    return $wiz_fe_loc if fe =~ /wizard/
    return $sf_fe_loc if fe =~ /stormfront/

    nil
  end

  # WARNING: do not call Lich.db.transaction { } (or run BEGIN/COMMIT by hand
  # on Lich.db) without handling a failed or interrupted COMMIT. If the thread
  # is killed while COMMIT waits for the lock, the transaction stays open on
  # this shared connection and holds the write lock until Lich exits. Nothing
  # calls Lich.db.transaction today. Databases opened with
  # Lich.open_sequel_sqlite roll back a failed or interrupted COMMIT; see
  # SQLiteBusyWait::Transactions.
  def Lich.db
    @@lich_db ||= open_sqlite_db("#{DATA_DIR}/lich.db3")
  end

  def Lich.init_db
    begin
      Lich.db.execute("CREATE TABLE IF NOT EXISTS script_setting (script TEXT NOT NULL, name TEXT NOT NULL, value BLOB, PRIMARY KEY(script, name));")
      Lich.db.execute("CREATE TABLE IF NOT EXISTS script_auto_settings (script TEXT NOT NULL, scope TEXT, hash BLOB, PRIMARY KEY(script, scope));")
      Lich.db.execute("CREATE TABLE IF NOT EXISTS lich_settings (name TEXT NOT NULL, value TEXT, PRIMARY KEY(name));")
      Lich.db.execute("CREATE TABLE IF NOT EXISTS uservars (scope TEXT NOT NULL, hash BLOB, PRIMARY KEY(scope));")
      # Session summary reporting table for process-level heartbeat metadata.
      # This schema is initialized with the rest of core DB setup to avoid
      # runtime DDL lock contention on first adapter access.
      Lich.db.execute("CREATE TABLE IF NOT EXISTS session_summary_state (pid INTEGER PRIMARY KEY, session_name TEXT, role TEXT, state TEXT, frontend TEXT, game_code TEXT, hidden INTEGER DEFAULT 0, started_at INTEGER, last_heartbeat_at INTEGER, os_seen_at INTEGER, os_seen INTEGER, os_name INTEGER, last_utilization_at INTEGER, metadata_json TEXT);")
      Lich.db.execute("CREATE INDEX IF NOT EXISTS idx_session_summary_state_session_name ON session_summary_state(session_name);")
      Lich.db.execute("CREATE INDEX IF NOT EXISTS idx_session_summary_state_heartbeat ON session_summary_state(last_heartbeat_at);")
      # Backward-compatible migration guards:
      # In dev/test transitions, older local tables may be missing newer columns.
      # We keep these ALTER blocks idempotent by tolerating duplicate-column errors.
      begin
        Lich.db.execute("ALTER TABLE session_summary_state ADD COLUMN os_seen_at INTEGER;")
      rescue SQLite3::SQLException => e
        raise unless e.message.include?('duplicate column name')
      end
      begin
        Lich.db.execute("ALTER TABLE session_summary_state ADD COLUMN os_seen INTEGER;")
      rescue SQLite3::SQLException => e
        raise unless e.message.include?('duplicate column name')
      end
      begin
        Lich.db.execute("ALTER TABLE session_summary_state ADD COLUMN os_name INTEGER;")
      rescue SQLite3::SQLException => e
        raise unless e.message.include?('duplicate column name')
      end
      if (RUBY_VERSION =~ /^2\.[012]\./)
        Lich.db.execute("CREATE TABLE IF NOT EXISTS trusted_scripts (name TEXT NOT NULL);")
      end
      Lich.db.execute("CREATE TABLE IF NOT EXISTS simu_game_entry (character TEXT NOT NULL, game_code TEXT NOT NULL, data BLOB, PRIMARY KEY(character, game_code));")
      Lich.db.execute("CREATE TABLE IF NOT EXISTS enable_inventory_boxes (player_id INTEGER NOT NULL, PRIMARY KEY(player_id));")
    rescue SQLite3::BusyException
      sleep 0.1
      retry
    end
  end

  def Lich.class_variable_get(*_a); nil; end

  def Lich.class_eval(*_a); nil; end

  def Lich.module_eval(*_a); nil; end

  # Whether Lich runs on Windows Ruby. Code that needs Windows (the Lich 4
  # Win32 bindings, the native message box, the registry) asks this rather
  # than testing defined?(Win32): requiring win32/registry also defines
  # ::Win32, so that constant says nothing about which Win32 methods exist.
  #
  # The match is the one init.rb has always used to decide whether to load
  # its Win32 bindings: "mingw" or "win" in the platform (mingw, mswin,
  # cygwin), but not darwin, whose name also contains "win".
  #
  # @param platform [String] the platform to classify; RUBY_PLATFORM unless
  #   given
  # @return [Boolean]
  def Lich.windows?(platform = RUBY_PLATFORM)
    platform.match?(/mingw|win/i) && !platform.match?(/darwin/i)
  end

  def Lich.log(msg)
    $stderr.puts "#{Time.now.strftime("%Y-%m-%d %H:%M:%S")}: #{msg}"
  end

  def Lich.deprecated(old_object = '', new_object = '', script_location = "#{Script.current.name || 'unknown'}", debug_log: true, fe_log: false, limit_log: true)
    msg = "Deprecated call to #{old_object} used in #{script_location}. Please change to #{new_object} instead!"
    return if limit_log && @@deprecated_log.include?(msg)
    Lich.log(msg) if debug_log
    Lich::Messaging.msg("bold", msg) if fe_log
    @@deprecated_log.push(msg) unless @@deprecated_log.include?(msg)
  end

  def Lich.show_deprecated_log
    @@deprecated_log.each do |msg|
      respond(msg)
    end
  end

  # Uses the native Windows message box; other hosts emit a diagnostic without a GUI prompt.
  # When stderr is the debug log, a terminal notice points to it. Non-Windows output
  # does not supply consent or emulate Yes/No responses. An error (icon: :error) with
  # no terminal attached is also shown through the GemCheck alert helpers, so a
  # desktop launch does not fail silently; the terminal and debug-log output is kept.
  # @param args [Hash] message, optional title, buttons, and icon
  # @return [Symbol, nil] Windows response, or nil for diagnostic-only/failure paths
  def Lich.msgbox(args)
    args = { message: args.to_s } unless args.is_a?(Hash)
    title = args[:title] || "Lich v#{LICH_VERSION}"
    if Lich.windows?
      require_relative 'common/windows_native'
      return Lich::Common::WindowsNative.message_box(
        message: args[:message], title: title, buttons: args[:buttons], icon: args[:icon]
      )
    else
      $stderr.puts(args[:message])
      if !$stderr.equal?(STDERR) && $stderr.respond_to?(:path)
        # init.rb redirects stderr to the debug log; main.rb can redirect
        # $stdout to the game client. STDOUT retains the terminal stream.
        begin
          STDOUT.puts "Lich encountered an error. See the debug log: #{$stderr.path}"
          STDOUT.flush
        rescue IOError, SystemCallError
          # A closed terminal or broken output pipe must not mask the logged error.
          nil
        end
      end
      Lich.msgbox_alert(args)
      return nil
    end
  end

  # Shows a non-Windows error through Lich::GemCheck.show_notice when no terminal
  # could have shown it (a Finder or desktop-entry launch). Original stdout and
  # stderr are probed because init.rb and main.rb redirect the $ variables. With
  # no helper loaded or a helper failure, the terminal and debug-log output
  # already written by Lich.msgbox stands.
  # @param args [Hash] message, optional title and icon, as given to Lich.msgbox
  # @return [Boolean] whether a helper was invoked
  def Lich.msgbox_alert(args)
    return false if Lich.windows?
    return false unless args[:icon] == :error
    return false if STDOUT.isatty || STDERR.isatty
    return false unless defined?(Lich::GemCheck) && Lich::GemCheck.respond_to?(:show_notice)

    Lich::GemCheck.show_notice(args[:message].to_s, title: args[:title] || "Lich v#{LICH_VERSION}")
    true
  rescue StandardError
    false
  end

  # The command that opens a Simutronics launch (.sal) file: the
  # Simutronics.Autolaunch handler's command, read from the Windows registry
  # (32-bit view) or from the Wine prefix. Its RealCommand value wins: it
  # holds the launcher's own command once --link-to-sal has pointed the
  # handler at Lich.
  #
  # @return [String, nil] the command, with %1 where the file goes; nil when
  #   no launcher is registered or the platform has no registry
  def Lich.get_simu_launcher
    if Lich.windows?
      require_relative 'common/windows_registry'
      key = 'Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command'
      launcher_cmd = Lich::Common::WindowsRegistry.read_string(key, 'RealCommand', view: 32)
      if launcher_cmd.nil? or launcher_cmd.empty?
        launcher_cmd = Lich::Common::WindowsRegistry.read_string(key, '', view: 32)
      end
      return launcher_cmd
    elsif defined?(Wine)
      launcher_cmd = Wine.registry_gets('HKEY_LOCAL_MACHINE\\Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command\\RealCommand')
      unless launcher_cmd and not launcher_cmd.empty?
        launcher_cmd = Wine.registry_gets('HKEY_LOCAL_MACHINE\\Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command\\')
      end
      return launcher_cmd
    else
      return nil
    end
  end

  def Lich.link_to_sge
    if Lich.windows?
      if Win32.admin?
        begin
          launcher_key = Win32.RegOpenKeyEx(:hKey => Win32::HKEY_LOCAL_MACHINE, :lpSubKey => 'Software\\Simutronics\\Launcher', :samDesired => (Win32::KEY_ALL_ACCESS | Win32::KEY_WOW64_32KEY))[:phkResult]
          r = Win32.RegQueryValueEx(:hKey => launcher_key, :lpValueName => 'RealDirectory')
          if (r[:return] == 0) and not r[:lpData].empty?
            # already linked
            return true
          end

          r = Win32.GetModuleFileName
          unless r[:return] > 0
            # fixme
            return false
          end

          new_launcher_dir = "\"#{r[:lpFilename]}\" \"#{File.expand_path($PROGRAM_NAME)}\" "
          r = Win32.RegQueryValueEx(:hKey => launcher_key, :lpValueName => 'Directory')
          launcher_dir = r[:lpData]
          r = Win32.RegSetValueEx(:hKey => launcher_key, :lpValueName => 'RealDirectory', :dwType => Win32::REG_SZ, :lpData => launcher_dir)
          return false unless (r == 0)

          r = Win32.RegSetValueEx(:hKey => launcher_key, :lpValueName => 'Directory', :dwType => Win32::REG_SZ, :lpData => new_launcher_dir)
          return (r == 0)
        ensure
          Win32.RegCloseKey(:hKey => launcher_key) rescue nil
        end
      else
        begin
          r = Win32.GetModuleFileName
          file = ((r[:return] > 0) ? r[:lpFilename] : 'rubyw.exe')
          params = "#{$PROGRAM_NAME.split(/\/|\\/).last} --link-to-sge"
          r = Win32.ShellExecuteEx(:lpVerb => 'runas', :lpFile => file, :lpDirectory => LICH_DIR.tr("/", "\\"), :lpParameters => params, :fMask => Win32::SEE_MASK_NOCLOSEPROCESS)
          if r[:return] > 0
            process_id = r[:hProcess]
            sleep 0.2 while Win32.GetExitCodeProcess(:hProcess => process_id)[:lpExitCode] == Win32::STILL_ACTIVE
            sleep 3
          else
            Win32.ShellExecute(:lpOperation => 'runas', :lpFile => file, :lpDirectory => LICH_DIR.tr("/", "\\"), :lpParameters => params)
            sleep 6
          end
        rescue
          Lich.msgbox(:message => $!)
        end
      end
    elsif defined?(Wine)
      launch_dir = Wine.registry_gets('HKEY_LOCAL_MACHINE\\Software\\Simutronics\\Launcher\\Directory')
      return false unless launch_dir

      lich_launch_dir = "#{File.expand_path($PROGRAM_NAME)} --wine=#{Wine::BIN} --wine-prefix=#{Wine::PREFIX}  "
      result = true
      if launch_dir
        if launch_dir =~ /lich/i
          $stdout.puts "--- warning: Lich appears to already be installed to the registry"
          Lich.log "warning: Lich appears to already be installed to the registry"
          Lich.log 'info: launch_dir: ' + launch_dir
        else
          result = result && Wine.registry_puts('HKEY_LOCAL_MACHINE\\Software\\Simutronics\\Launcher\\RealDirectory', launch_dir)
          result = result && Wine.registry_puts('HKEY_LOCAL_MACHINE\\Software\\Simutronics\\Launcher\\Directory', lich_launch_dir)
        end
      end
      return result
    else
      return false
    end
  end

  def Lich.unlink_from_sge
    if Lich.windows?
      if Win32.admin?
        begin
          launcher_key = Win32.RegOpenKeyEx(:hKey => Win32::HKEY_LOCAL_MACHINE, :lpSubKey => 'Software\\Simutronics\\Launcher', :samDesired => (Win32::KEY_ALL_ACCESS | Win32::KEY_WOW64_32KEY))[:phkResult]
          real_directory = Win32.RegQueryValueEx(:hKey => launcher_key, :lpValueName => 'RealDirectory')[:lpData]
          if real_directory.nil? or real_directory.empty?
            # not linked
            return true
          end

          r = Win32.RegSetValueEx(:hKey => launcher_key, :lpValueName => 'Directory', :dwType => Win32::REG_SZ, :lpData => real_directory)
          return false unless (r == 0)

          r = Win32.RegDeleteValue(:hKey => launcher_key, :lpValueName => 'RealDirectory')
          return (r == 0)
        ensure
          Win32.RegCloseKey(:hKey => launcher_key) rescue nil
        end
      else
        begin
          r = Win32.GetModuleFileName
          file = ((r[:return] > 0) ? r[:lpFilename] : 'rubyw.exe')
          params = "#{$PROGRAM_NAME.split(/\/|\\/).last} --unlink-from-sge"
          r = Win32.ShellExecuteEx(:lpVerb => 'runas', :lpFile => file, :lpDirectory => LICH_DIR.tr("/", "\\"), :lpParameters => params, :fMask => Win32::SEE_MASK_NOCLOSEPROCESS)
          if r[:return] > 0
            process_id = r[:hProcess]
            sleep 0.2 while Win32.GetExitCodeProcess(:hProcess => process_id)[:lpExitCode] == Win32::STILL_ACTIVE
            sleep 3
          else
            Win32.ShellExecute(:lpOperation => 'runas', :lpFile => file, :lpDirectory => LICH_DIR.tr("/", "\\"), :lpParameters => params)
            sleep 6
          end
        rescue
          Lich.msgbox(:message => $!)
        end
      end
    elsif defined?(Wine)
      real_launch_dir = Wine.registry_gets('HKEY_LOCAL_MACHINE\\Software\\Simutronics\\Launcher\\RealDirectory')
      result = true
      if real_launch_dir and not real_launch_dir.empty?
        result = result && Wine.registry_puts('HKEY_LOCAL_MACHINE\\Software\\Simutronics\\Launcher\\Directory', real_launch_dir)
        result = result && Wine.registry_puts('HKEY_LOCAL_MACHINE\\Software\\Simutronics\\Launcher\\RealDirectory', '')
      end
      return result
    else
      return false
    end
  end

  def Lich.link_to_sal
    if Lich.windows?
      if Win32.admin?
        begin
          # fixme: 64 bit browsers?
          launcher_key = Win32.RegOpenKeyEx(:hKey => Win32::HKEY_LOCAL_MACHINE, :lpSubKey => 'Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command', :samDesired => (Win32::KEY_ALL_ACCESS | Win32::KEY_WOW64_32KEY))[:phkResult]
          r = Win32.RegQueryValueEx(:hKey => launcher_key, :lpValueName => 'RealCommand')
          if (r[:return] == 0) and not r[:lpData].empty?
            # already linked
            return true
          end

          r = Win32.GetModuleFileName
          unless r[:return] > 0
            # fixme
            return false
          end

          new_launcher_cmd = "\"#{r[:lpFilename]}\" \"#{File.expand_path($PROGRAM_NAME)}\" %1"
          r = Win32.RegQueryValueEx(:hKey => launcher_key)
          launcher_cmd = r[:lpData]
          r = Win32.RegSetValueEx(:hKey => launcher_key, :lpValueName => 'RealCommand', :dwType => Win32::REG_SZ, :lpData => launcher_cmd)
          return false unless (r == 0)

          r = Win32.RegSetValueEx(:hKey => launcher_key, :dwType => Win32::REG_SZ, :lpData => new_launcher_cmd)
          return (r == 0)
        ensure
          Win32.RegCloseKey(:hKey => launcher_key) rescue nil
        end
      else
        begin
          r = Win32.GetModuleFileName
          file = ((r[:return] > 0) ? r[:lpFilename] : 'rubyw.exe')
          params = "#{$PROGRAM_NAME.split(/\/|\\/).last} --link-to-sal"
          r = Win32.ShellExecuteEx(:lpVerb => 'runas', :lpFile => file, :lpDirectory => LICH_DIR.tr("/", "\\"), :lpParameters => params, :fMask => Win32::SEE_MASK_NOCLOSEPROCESS)
          if r[:return] > 0
            process_id = r[:hProcess]
            sleep 0.2 while Win32.GetExitCodeProcess(:hProcess => process_id)[:lpExitCode] == Win32::STILL_ACTIVE
            sleep 3
          else
            Win32.ShellExecute(:lpOperation => 'runas', :lpFile => file, :lpDirectory => LICH_DIR.tr("/", "\\"), :lpParameters => params)
            sleep 6
          end
        rescue
          Lich.msgbox(:message => $!)
        end
      end
    elsif defined?(Wine)
      launch_cmd = Wine.registry_gets('HKEY_LOCAL_MACHINE\\Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command\\')
      return false unless launch_cmd

      new_launch_cmd = "#{File.expand_path($PROGRAM_NAME)} --wine=#{Wine::BIN} --wine-prefix=#{Wine::PREFIX} %1"
      result = true
      if launch_cmd
        if launch_cmd =~ /lich/i
          $stdout.puts "--- warning: Lich appears to already be installed to the registry"
          Lich.log "warning: Lich appears to already be installed to the registry"
          Lich.log 'info: launch_cmd: ' + launch_cmd
        else
          result = result && Wine.registry_puts('HKEY_LOCAL_MACHINE\\Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command\\RealCommand', launch_cmd)
          result = result && Wine.registry_puts('HKEY_LOCAL_MACHINE\\Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command\\', new_launch_cmd)
        end
      end
      return result
    else
      return false
    end
  end

  def Lich.unlink_from_sal
    if Lich.windows?
      if Win32.admin?
        begin
          launcher_key = Win32.RegOpenKeyEx(:hKey => Win32::HKEY_LOCAL_MACHINE, :lpSubKey => 'Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command', :samDesired => (Win32::KEY_ALL_ACCESS | Win32::KEY_WOW64_32KEY))[:phkResult]
          real_directory = Win32.RegQueryValueEx(:hKey => launcher_key, :lpValueName => 'RealCommand')[:lpData]
          if real_directory.nil? or real_directory.empty?
            # not linked
            return true
          end

          r = Win32.RegSetValueEx(:hKey => launcher_key, :dwType => Win32::REG_SZ, :lpData => real_directory)
          return false unless (r == 0)

          r = Win32.RegDeleteValue(:hKey => launcher_key, :lpValueName => 'RealCommand')
          return (r == 0)
        ensure
          Win32.RegCloseKey(:hKey => launcher_key) rescue nil
        end
      else
        begin
          r = Win32.GetModuleFileName
          file = ((r[:return] > 0) ? r[:lpFilename] : 'rubyw.exe')
          params = "#{$PROGRAM_NAME.split(/\/|\\/).last} --unlink-from-sal"
          r = Win32.ShellExecuteEx(:lpVerb => 'runas', :lpFile => file, :lpDirectory => LICH_DIR.tr("/", "\\"), :lpParameters => params, :fMask => Win32::SEE_MASK_NOCLOSEPROCESS)
          if r[:return] > 0
            process_id = r[:hProcess]
            sleep 0.2 while Win32.GetExitCodeProcess(:hProcess => process_id)[:lpExitCode] == Win32::STILL_ACTIVE
            sleep 3
          else
            Win32.ShellExecute(:lpOperation => 'runas', :lpFile => file, :lpDirectory => LICH_DIR.tr("/", "\\"), :lpParameters => params)
            sleep 6
          end
        rescue
          Lich.msgbox(:message => $!)
        end
      end
    elsif defined?(Wine)
      real_launch_cmd = Wine.registry_gets('HKEY_LOCAL_MACHINE\\Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command\\RealCommand')
      result = true
      if real_launch_cmd and not real_launch_cmd.empty?
        result = result && Wine.registry_puts('HKEY_LOCAL_MACHINE\\Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command\\', real_launch_cmd)
        result = result && Wine.registry_puts('HKEY_LOCAL_MACHINE\\Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command\\RealCommand', '')
      end
      return result
    else
      return false
    end
  end

  def Lich.hosts_file
    Lich.find_hosts_file if @@hosts_file.nil?
    return @@hosts_file
  end

  # Use +path+ as the hosts file instead of looking for the system one
  # (--hosts-file=PATH or --hosts-dir=DIR). modify_hosts and restore_hosts
  # then edit that file; a path that does not exist means neither changes
  # anything, so the game host is not redirected through a hosts file.
  #
  # @param path [String] the hosts file to use
  # @return [String] +path+
  def Lich.hosts_file=(path)
    @@hosts_file = path
  end

  # Finds the system hosts file and remembers it as Lich.hosts_file. On
  # Windows that is the directory the Tcpip DataBasePath registry value
  # names (with %SystemRoot% expanded), then the default under windir, then
  # any drive's Windows directory; elsewhere /etc/hosts or
  # /private/etc/hosts.
  #
  # @return [String, false] the path, or false when none exists
  def Lich.find_hosts_file
    if Lich.windows?
      require_relative 'common/windows_registry'
      hosts_path = Lich::Common::WindowsRegistry.read_string(
        'System\\CurrentControlSet\\Services\\Tcpip\\Parameters', 'DataBasePath'
      )
      if hosts_path
        windir = (ENV['windir'] || ENV['SYSTEMROOT'] || 'c:\windows')
        hosts_path = hosts_path.gsub(/%SystemRoot%/i, windir)
        hosts_file = "#{hosts_path}\\hosts"
        if File.exist?(hosts_file)
          return (@@hosts_file = hosts_file)
        end
      end
      if (windir = (ENV['windir'] || ENV['SYSTEMROOT'])) and File.exist?("#{windir}\\system32\\drivers\\etc\\hosts")
        return (@@hosts_file = "#{windir}\\system32\\drivers\\etc\\hosts")
      end

      for drive in ['C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M', 'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z']
        for windir in ['winnt', 'windows']
          if File.exist?("#{drive}:\\#{windir}\\system32\\drivers\\etc\\hosts")
            return (@@hosts_file = "#{drive}:\\#{windir}\\system32\\drivers\\etc\\hosts")
          end
        end
      end
    else # Linux/Mac
      if File.exist?('/etc/hosts')
        return (@@hosts_file = '/etc/hosts')
      elsif File.exist?('/private/etc/hosts')
        return (@@hosts_file = '/private/etc/hosts')
      end
    end
    return (@@hosts_file = false)
  end

  def Lich.modify_hosts(game_host)
    if Lich.hosts_file and File.exist?(Lich.hosts_file)
      at_exit { Lich.restore_hosts }
      Lich.restore_hosts
      if File.exist?("#{Lich.hosts_file}.bak")
        return false
      end

      begin
        # copy hosts to hosts.bak
        File.open("#{Lich.hosts_file}.bak", 'w') { |hb| File.open(Lich.hosts_file) { |h| hb.write(h.read) } }
      rescue
        File.unlink("#{Lich.hosts_file}.bak") if File.exist?("#{Lich.hosts_file}.bak")
        return false
      end
      File.open(Lich.hosts_file, 'a') { |f| f.write "\r\n127.0.0.1\t\t#{game_host}" }
      return true
    else
      return false
    end
  end

  def Lich.restore_hosts
    if Lich.hosts_file and File.exist?(Lich.hosts_file)
      begin
        # fixme: use rename instead?  test rename on windows
        if File.exist?("#{Lich.hosts_file}.bak")
          File.open("#{Lich.hosts_file}.bak") { |infile|
            File.open(Lich.hosts_file, 'w') { |outfile|
              outfile.write(infile.read)
            }
          }
          File.unlink "#{Lich.hosts_file}.bak"
        end
      rescue
        $stdout.puts "--- error: restore_hosts: #{$!}"
        Lich.log "error: restore_hosts: #{$!}\n\t#{$!.backtrace.join("\n\t")}"
        exit(1)
      end
    end
  end

  def Lich.inventory_boxes(player_id)
    begin
      v = Lich.db.get_first_value('SELECT player_id FROM enable_inventory_boxes WHERE player_id=?;', [player_id.to_i])
    rescue SQLite3::BusyException
      sleep 0.1
      retry
    end
    if v
      true
    else
      false
    end
  end

  def Lich.set_inventory_boxes(player_id, enabled)
    if enabled
      begin
        Lich.db.execute('INSERT OR REPLACE INTO enable_inventory_boxes values(?);', [player_id.to_i])
      rescue SQLite3::BusyException
        sleep 0.1
        retry
      end
    else
      begin
        Lich.db.execute('DELETE FROM enable_inventory_boxes where player_id=?;', [player_id.to_i])
      rescue SQLite3::BusyException
        sleep 0.1
        retry
      end
    end
    nil
  end

  def Lich.win32_launch_method
    begin
      val = Lich.db.get_first_value("SELECT value FROM lich_settings WHERE name='win32_launch_method';")
    rescue SQLite3::BusyException
      sleep 0.1
      retry
    end
    val
  end

  def Lich.win32_launch_method=(val)
    begin
      Lich.db.execute("INSERT OR REPLACE INTO lich_settings(name,value) values('win32_launch_method',?);", [val.to_s.encode('UTF-8')])
    rescue SQLite3::BusyException
      sleep 0.1
      retry
    end
  end

  def Lich.fix_game_host_port(gamehost, gameport)
    if (gamehost == 'gs3.simutronics.net') and (gameport.to_i == 4900)
      gamehost = 'storm.gs4.game.play.net'
      gameport = 10024
    elsif (gamehost == 'gs4.simutronics.net') and (gameport.to_i == 10321)
      gamehost = 'storm.gs4.game.play.net'
      gameport = 10324
    elsif (gamehost == 'prime.dr.game.play.net') and (gameport.to_i == 4901)
      gamehost = 'dr.simutronics.net'
      gameport = 11024
    end
    [gamehost, gameport]
  end

  def Lich.break_game_host_port(gamehost, gameport)
    if (gamehost == 'storm.gs4.game.play.net') and (gameport.to_i == 10324)
      gamehost = 'gs4.simutronics.net'
      gameport = 10321
    elsif (gamehost == 'storm.gs4.game.play.net') and (gameport.to_i == 10024)
      gamehost = 'gs3.simutronics.net'
      gameport = 4900
    elsif (gamehost == 'dr.simutronics.net') and (gameport.to_i == 11024)
      gamehost = 'prime.dr.game.play.net'
      gameport = 4901
    end
    [gamehost, gameport]
  end

  # new feature GUI / internal settings states

  def Lich.debug_messaging
    if @@debug_messaging.nil?
      begin
        val = Lich.db.get_first_value("SELECT value FROM lich_settings WHERE name='debug_messaging';")
      rescue SQLite3::BusyException
        sleep 0.1
        retry
      end
      @@debug_messaging = (val.to_s =~ /on|true|yes/ ? true : false)
      Lich.debug_messaging = @@debug_messaging
    end
    return @@debug_messaging
  end

  def Lich.debug_messaging=(val)
    @@debug_messaging = (val.to_s =~ /on|true|yes/ ? true : false)
    begin
      Lich.db.execute("INSERT OR REPLACE INTO lich_settings(name,value) values('debug_messaging',?);", [@@debug_messaging.to_s.encode('UTF-8')])
    rescue SQLite3::BusyException
      sleep 0.1
      retry
    end
  end

  # Shared Lich.db uses a Ruby busy handler that releases the GVL while
  # waiting (5000 ms per attempt by default). The calling thread still waits.
  # Two attempts plus one 100 ms pause bound each operation's default lock
  # waiting to about 10.1 seconds plus execution overhead. Failed writes raise;
  # hot-path reads use an uncached default unless a command requests strict reads.
  DISPLAY_SETTINGS_MAX_ATTEMPTS = 2
  DISPLAY_SETTINGS_RETRY_DELAY = 0.1
  DISPLAY_SETTINGS_RETRY_COOLDOWN = 30.0

  # Commands and one-shot startup actions must not act on a busy-read default.
  # Nested callers retain the outer strict scope, even when a read raises.
  # @yield reads display settings through their public accessors
  # @return [Object] the block result
  def self.with_strict_display_reads
    previous = Thread.current[:lich_strict_display_reads]
    Thread.current[:lich_strict_display_reads] = true
    yield
  ensure
    Thread.current[:lich_strict_display_reads] = previous
  end

  def self.display_read_cooling_down?
    retry_at = @display_read_retry_at
    !Thread.current[:lich_strict_display_reads] && retry_at &&
      Process.clock_gettime(Process::CLOCK_MONOTONIC) < retry_at
  end

  # Retries one display-setting read or write after transient contention.
  # @yield performs one DB operation
  # @return [Object] the operation's result
  # @raise [SQLite3::BusyException] when the final attempt remains busy
  def self.with_display_settings_retry
    attempts = 0
    begin
      attempts += 1
      yield
    rescue SQLite3::BusyException
      raise if attempts >= DISPLAY_SETTINGS_MAX_ATTEMPTS

      sleep DISPLAY_SETTINGS_RETRY_DELAY
      retry
    end
  end

  # Loads and normalizes an unresolved display value under the same lock as
  # writes, so a concurrent cold read cannot overwrite a successful update.
  # @param name [Symbol] the internal display setting name
  # @yieldparam value [String, nil] the stored value, or nil for no row
  # @return [Boolean, String, nil] cached value, or an uncached default while busy
  def self.read_display_setting(name)
    # Warm rendering reads may use the last published value during a write.
    cached = @display_settings_cache[name]
    return cached unless cached.nil?
    return yield(nil) if display_read_cooling_down?

    @display_settings_mutex.synchronize do
      cached = @display_settings_cache[name]
      return cached unless cached.nil?
      return yield(nil) if display_read_cooling_down?

      stored = begin
        with_display_settings_retry do
          Lich.db.get_first_value("SELECT value FROM lich_settings WHERE name='#{name}';")
        end
      rescue SQLite3::BusyException
        raise if Thread.current[:lich_strict_display_reads]

        # A rendering/hook read must not remove the hook or abort the parser.
        # Share the cooldown across cold settings in this render/session.
        # Defaults remain uncached, so expiry can load the saved choice.
        @display_read_retry_at = Process.clock_gettime(Process::CLOCK_MONOTONIC) + DISPLAY_SETTINGS_RETRY_COOLDOWN
        return yield(nil)
      end
      @display_settings_cache[name] = yield(stored)
    end
  end

  # Persists first, then publishes the cache while still holding the display
  # lock. Competing writes therefore leave the cache at the last saved value.
  # Defer raised exceptions through publication. A thread kill invalidates an
  # unfinished publication so the next read reloads the saved value. Explicit
  # writes propagate synchronous DB failures and retain the previous cache.
  # @param name [Symbol] the internal display setting name
  # @param value [Boolean, String] the normalized value to save
  # @param automatic [Boolean] cooldown and log optional subtitle UID writes
  # @return [Boolean, String, nil] saved value, or nil for a skipped automatic write
  def self.write_display_setting(name, value, automatic: false)
    @display_settings_mutex.synchronize do
      publication_pending = false
      if automatic
        return if @display_settings_cache[name] == true
        return if @display_uid_retry_at && Process.clock_gettime(Process::CLOCK_MONOTONIC) < @display_uid_retry_at
      end

      Thread.handle_interrupt(Exception => :never) do
        publication_pending = true
        with_display_settings_retry do
          Lich.db.execute("INSERT OR REPLACE INTO lich_settings(name,value) values('#{name}',?);",
                          [value.to_s.encode('UTF-8')])
        end
        @display_settings_cache[name] = value
        publication_pending = false
        @display_read_retry_at = nil
        @display_uid_retry_at = nil if name == :display_uid
        value
      end
    rescue SQLite3::Exception => e
      publication_pending = false
      raise unless automatic

      # Optional subtitle persistence must not abort parsing or retry every room.
      # Retain the prior value; the next numbered subtitle after expiry retries.
      @display_uid_retry_at = Process.clock_gettime(Process::CLOCK_MONOTONIC) + DISPLAY_SETTINGS_RETRY_COOLDOWN
      Lich.log "warning: could not persist automatic display_uid: #{e.message}"
      nil
    ensure
      if publication_pending
        @display_settings_cache.delete(name)
        @display_read_retry_at = nil
      end
    end
  end
  private_class_method :with_display_settings_retry, :read_display_setting, :write_display_setting,
                       :display_read_cooling_down?

  # Explicit setters bypass this cooldown and clear it after a successful save.
  def self.enable_display_uid_automatically
    write_display_setting(:display_uid, true, automatic: true)
  end

  def Lich.display_lichid
    read_display_setting(:display_lichid) do |val|
      val = (XMLData.game =~ /^GS/ ? true : false) if val.nil? && XMLData.game != ""
      val.nil? ? nil : val.to_s.match?(/on|true|yes/)
    end
  end

  def Lich.display_lichid=(val)
    write_display_setting(:display_lichid, val.to_s.match?(/on|true|yes/))
  end

  def Lich.hide_uid_flag
    read_display_setting(:hide_uid_flag) do |val|
      val = false if val.nil? && XMLData.game != ""
      val.nil? ? nil : val.to_s.match?(/on|true|yes/)
    end
  end

  def Lich.hide_uid_flag=(val)
    write_display_setting(:hide_uid_flag, val.to_s.match?(/on|true|yes/))
  end

  # Whether the client gets the character's room view without its
  # description while DragonRealms' FLAG DESCRIPTION is OFF (";display
  # descflag"). Works around the Saga-identity stream ignoring the flag; see
  # Lich::Common::RoomDescriptionFilter. Off by default.
  # @return [Boolean, nil] nil until a game is identified and no value is stored
  def Lich.follow_description_flag
    read_display_setting(:follow_description_flag) do |val|
      val = false if val.nil? && XMLData.game != ""
      val.nil? ? nil : val.to_s.match?(/on|true|yes/)
    end
  end

  # Sets and persists the room description filter toggle.
  # @param val [Boolean, String] truthy values are any of on/true/yes
  def Lich.follow_description_flag=(val)
    write_display_setting(:follow_description_flag, val.to_s.match?(/on|true|yes/))
  end

  # Whether Lich's proxy forwards a front end's own /FE: handshake instead of
  # replacing it with Lich's client string (Frontend.proxy_handshake). The
  # kill switch for that replacement; the --keep-fe-string flag does the same
  # for one launch. Persisted in the lich_settings table, shared across
  # characters, read at the handshake. Default false, also when the read fails.
  # @return [Boolean]
  def Lich.keep_fe_string
    if @@keep_fe_string.nil?
      begin
        val = Lich.db.get_first_value("SELECT value FROM lich_settings WHERE name='keep_fe_string';")
      rescue SQLite3::BusyException
        sleep 0.1
        retry
      end
      @@keep_fe_string = val.to_s.strip.match?(/\A(?:on|true|yes)\z/i)
    end
    @@keep_fe_string
  rescue StandardError => e
    # Read on the login path: a settings failure must not stop the handshake.
    Lich.log "warning: could not read keep_fe_string, replacing the client string: #{e}"
    false
  end

  # Sets and persists the handshake kill switch; takes effect at the next login.
  # @param val [Boolean, String] true, or any of on/true/yes
  def Lich.keep_fe_string=(val)
    @@keep_fe_string = val.to_s.strip.match?(/\A(?:on|true|yes)\z/i)
    begin
      Lich.db.execute("INSERT OR REPLACE INTO lich_settings(name,value) values('keep_fe_string',?);", [@@keep_fe_string.to_s.encode('UTF-8')])
    rescue SQLite3::BusyException
      sleep 0.1
      retry
    end
  end

  def Lich.core_updated_with_lich_version
    begin
      val = Lich.db.get_first_value("SELECT value FROM lich_settings WHERE name='core_updated_with_lich_version';")
    rescue SQLite3::BusyException
      sleep 0.1
      retry
    end
    return val.to_s
  end

  def Lich.core_updated_with_lich_version=(val)
    begin
      Lich.db.execute("INSERT OR REPLACE INTO lich_settings(name,value) values('core_updated_with_lich_version',?);", [val.to_s.encode('UTF-8')])
    rescue SQLite3::BusyException
      sleep 0.1
      retry
    end
  end

  def Lich.display_uid
    read_display_setting(:display_uid) do |val|
      val = (XMLData.game =~ /^GS/ ? true : false) if val.nil? && XMLData.game != ""
      val.nil? ? nil : val.to_s.match?(/on|true|yes/)
    end
  end

  def Lich.display_uid=(val)
    write_display_setting(:display_uid, val.to_s.match?(/on|true|yes/))
  end

  # The valid values for Lich.display_roomid_location.
  ROOMID_LOCATIONS = %w[title line both].freeze

  # Where DragonRealms renders the optional room id / UID chosen via ;display lichid and
  # ;display uid: "title" injects into the room-name line (visible on every front-end),
  # "line" is the historical "Room Number:" line below the room, and "both" does both.
  # GemStone ignores this setting (it always injects into the title line). The value is
  # read fresh from the lich_settings table on first access and then memoized.
  # @return [String, nil] one of ROOMID_LOCATIONS, or nil before a game has been identified
  def Lich.display_roomid_location
    read_display_setting(:display_roomid_location) do |val|
      val = "line" if val.nil? && XMLData.game != ""
      val.nil? ? nil : (ROOMID_LOCATIONS.include?(val) ? val : "line")
    end
  end

  # Sets the DragonRealms room-id display placement and persists it. An unrecognized value is
  # ignored (the current setting is retained) so a typo can never blank the display or feed the
  # renderer an invalid placement.
  # @param val [String, Symbol] one of ROOMID_LOCATIONS ("title", "line", or "both"); case-insensitive
  # @return [void]
  def Lich.display_roomid_location=(val)
    normalized = val.to_s.downcase
    return unless ROOMID_LOCATIONS.include?(normalized)

    write_display_setting(:display_roomid_location, normalized)
  end

  def Lich.display_exits
    read_display_setting(:display_exits) do |val|
      val = false if val.nil? && XMLData.game != ""
      val.nil? ? nil : val.to_s.match?(/on|true|yes/)
    end
  end

  def Lich.display_exits=(val)
    write_display_setting(:display_exits, val.to_s.match?(/on|true|yes/))
  end

  def Lich.display_stringprocs
    read_display_setting(:display_stringprocs) do |val|
      val = false if val.nil? && XMLData.game != ""
      val.nil? ? nil : val.to_s.match?(/on|true|yes/)
    end
  end

  def Lich.display_stringprocs=(val)
    write_display_setting(:display_stringprocs, val.to_s.match?(/on|true|yes/))
  end

  # Whether room exits are rendered as clickable command links (a <d> tag) or as
  # plain text in room-display output. Persisted in the lich_settings table and
  # shared across characters. When no value has been saved yet, the default is
  # game-aware: DragonRealms defaults to off (plain text, matching the retired
  # roomnumbers.lic look) while GemStone and any other game default to on
  # (clickable links, the pre-existing core behavior).
  # @return [Boolean, nil] true when exits should be clickable links; nil until
  #   the game is identified (XMLData.game still blank), matching the pre-existing
  #   display_* getters. Callers treat nil as falsy.
  def Lich.display_room_links
    read_display_setting(:display_room_links) do |val|
      val = (XMLData.game =~ /^DR/ ? false : true) if val.nil? && XMLData.game != ""
      val.nil? ? nil : val.to_s.match?(/on|true|yes/)
    end
  end

  # Sets and persists the room-exit link toggle.
  # @param val [Boolean, String] truthy values are any of on/true/yes
  # @return [Boolean, String] the value passed in - Ruby assignment methods
  #   always return their argument, not the method body's result
  def Lich.display_room_links=(val)
    write_display_setting(:display_room_links, val.to_s.match?(/on|true|yes/))
  end

  # Whether front ends that render stream windows (the streams capability)
  # get the Lich Scripts window: the running scripts with pause/unpause and
  # kill links, drawn by Lich (";display scriptwindow"). Off by default. A
  # client that declared script_list gets the running-script data whatever
  # this says (see Lich::Common::ScriptListFeed). Persisted in the
  # lich_settings table.
  # @return [Boolean, nil] nil until a game is identified and no value is stored
  def Lich.display_script_window
    read_display_setting(:display_script_window) do |val|
      val = false if val.nil? && XMLData.game != ""
      val.nil? ? nil : val.to_s.match?(/on|true|yes/)
    end
  end

  # Sets and persists the Lich Scripts window toggle, then draws the window
  # for the clients that now get it, or clears it for those that no longer do.
  # @param val [Boolean, String] truthy values are any of on/true/yes
  def Lich.display_script_window=(val)
    enabled = val.to_s.match?(/on|true|yes/)
    write_display_setting(:display_script_window, enabled)
    Lich::Common::ScriptListFeed.window_setting_changed(enabled) if defined?(Lich::Common::ScriptListFeed)
  end

  # Whether the Lich-injected room lines (Room Number, Room Exits, StringProcs)
  # are wrapped in the fixed-width mono style. Persisted in the lich_settings
  # table and shared across characters. When no value has been saved yet, the
  # default is game-aware: DragonRealms defaults to on (mono, matching the
  # retired roomnumbers.lic look) while GemStone and any other game default to
  # off (the proportional game font, the pre-existing core behavior). The mono
  # wrapper is only emitted on mono-capable frontends (see Frontend.supports_mono?).
  # @return [Boolean, nil] true when the lines should render in the mono style;
  #   nil until the game is identified (XMLData.game still blank), matching the
  #   pre-existing display_* getters. Callers treat nil as falsy.
  def Lich.display_room_mono
    read_display_setting(:display_room_mono) do |val|
      val = (XMLData.game =~ /^DR/ ? true : false) if val.nil? && XMLData.game != ""
      val.nil? ? nil : val.to_s.match?(/on|true|yes/)
    end
  end

  # Sets and persists the room-line mono-font toggle.
  # @param val [Boolean, String] truthy values are any of on/true/yes
  # @return [Boolean, String] the value passed in - Ruby assignment methods
  #   always return their argument, not the method body's result
  def Lich.display_room_mono=(val)
    write_display_setting(:display_room_mono, val.to_s.match?(/on|true|yes/))
  end

  def Lich.display_expgains
    read_display_setting(:display_expgains) do |val|
      val = ($frontend == 'genie' ? 'false' : 'true') if val.nil? && XMLData.game != ""
      val.nil? ? nil : val.to_s.match?(/on|true|yes/)
    end
  end

  def Lich.display_expgains=(val)
    write_display_setting(:display_expgains, val.to_s.match?(/on|true|yes/))
  end

  def Lich.track_autosort_state
    if @@track_autosort_state.nil?
      begin
        val = Lich.db.get_first_value("SELECT value FROM lich_settings WHERE name='track_autosort_state';")
      rescue SQLite3::BusyException
        sleep 0.1
        retry
      end
      @@track_autosort_state = (val.to_s =~ /on|true|yes/ ? true : false)
    end
    return @@track_autosort_state
  end

  def Lich.track_autosort_state=(val)
    @@track_autosort_state = (val.to_s =~ /on|true|yes/ ? true : false)
    begin
      Lich.db.execute("INSERT OR REPLACE INTO lich_settings(name,value) values('track_autosort_state',?);", [@@track_autosort_state.to_s.encode('UTF-8')])
    rescue SQLite3::BusyException
      sleep 0.1
      retry
    end
  end

  def Lich.track_dark_mode
    if @@track_dark_mode.nil?
      begin
        val = Lich.db.get_first_value("SELECT value FROM lich_settings WHERE name='track_dark_mode';")
      rescue SQLite3::BusyException
        sleep 0.1
        retry
      end
      @@track_dark_mode = (val.to_s =~ /on|true|yes/ ? true : false)
    end
    return @@track_dark_mode
  end

  def Lich.track_dark_mode=(val)
    @@track_dark_mode = (val.to_s =~ /on|true|yes/ ? true : false)
    begin
      Lich.db.execute("INSERT OR REPLACE INTO lich_settings(name,value) values('track_dark_mode',?);", [@@track_dark_mode.to_s.encode('UTF-8')])
    rescue SQLite3::BusyException
      sleep 0.1
      retry
    end
  end

  def Lich.track_layout_state
    if @@track_layout_state.nil?
      begin
        val = Lich.db.get_first_value("SELECT value FROM lich_settings WHERE name='track_layout_state';")
      rescue SQLite3::BusyException
        sleep 0.1
        retry
      end
      @@track_layout_state = (val.to_s =~ /on|true|yes/ ? true : false)
    end
    return @@track_layout_state
  end

  def Lich.track_layout_state=(val)
    @@track_layout_state = (val.to_s =~ /on|true|yes/ ? true : false)
    begin
      Lich.db.execute("INSERT OR REPLACE INTO lich_settings(name,value) values('track_layout_state',?);", [@@track_layout_state.to_s.encode('UTF-8')])
    rescue SQLite3::BusyException
      sleep 0.1
      retry
    end
  end

  # Returns persisted launcher mode state for GUI login flow.
  #
  # @return [Boolean] true when persistent multi-launch mode is enabled
  def Lich.track_persistent_launcher_mode
    if @@track_persistent_launcher_mode.nil?
      begin
        val = Lich.db.get_first_value("SELECT value FROM lich_settings WHERE name='track_persistent_launcher_mode';")
      rescue SQLite3::BusyException
        sleep 0.1
        retry
      end
      @@track_persistent_launcher_mode = (val.to_s =~ /on|true|yes/ ? true : false)
    end
    return @@track_persistent_launcher_mode
  end

  # Persists launcher mode state for GUI login flow.
  #
  # @param val [Object] truthy/falsey value parsed to Boolean
  # @return [void]
  def Lich.track_persistent_launcher_mode=(val)
    @@track_persistent_launcher_mode = (val.to_s =~ /on|true|yes/ ? true : false)
    begin
      Lich.db.execute("INSERT OR REPLACE INTO lich_settings(name,value) values('track_persistent_launcher_mode',?);", [@@track_persistent_launcher_mode.to_s.encode('UTF-8')])
    rescue SQLite3::BusyException
      sleep 0.1
      retry
    end
  end

  # Default number of debug log files to retain when no user preference is set.
  #
  # @return [Integer] the built-in retention limit
  MAX_DEBUG_LOGS_DEFAULT = 20

  # Minimum allowed value for max_debug_logs to prevent accidental deletion
  # of all log files.
  #
  # @return [Integer] the floor value enforced by the setter
  MAX_DEBUG_LOGS_MINIMUM = 1

  # Returns the maximum number of debug log files to retain in the temp
  # directory. The value is lazily loaded from the +lich_settings+ database
  # table on first access, then cached in a class variable for subsequent
  # calls. When no persisted value exists, falls back to
  # {MAX_DEBUG_LOGS_DEFAULT}.
  #
  # The first read is tried {DISPLAY_SETTINGS_MAX_ATTEMPTS} times while the
  # database is locked (about 10 seconds with the default busy timeout) and
  # then raises. Nothing is cached in that case, so a later call reads again.
  #
  # @return [Integer] the configured retention limit (>= {MAX_DEBUG_LOGS_MINIMUM})
  # @raise [SQLite3::BusyException] when the database is still locked after the last attempt
  #
  # @example Query the current setting in-game
  #   ;e respond Lich.max_debug_logs
  #
  # @see Lich.max_debug_logs=
  # @see Lich.cleanup_debug_logs
  def Lich.max_debug_logs
    cached = @@max_debug_logs
    return cached unless cached.nil?

    # Loaded under the setter's lock, so a first read that overlaps a write
    # cannot put the older stored value back in the cache after it.
    @max_debug_logs_mutex.synchronize do
      cached = @@max_debug_logs
      return cached unless cached.nil?

      val = with_display_settings_retry do
        Lich.db.get_first_value("SELECT value FROM lich_settings WHERE name='max_debug_logs';")
      end
      @@max_debug_logs = val.nil? ? MAX_DEBUG_LOGS_DEFAULT : [val.to_i, MAX_DEBUG_LOGS_MINIMUM].max
    end
  end

  # Persists the maximum number of debug log files to retain. Values below
  # {MAX_DEBUG_LOGS_MINIMUM} are clamped to prevent accidental deletion of
  # all logs.
  #
  # The value is saved first and cached only once the save succeeded. The save
  # is tried {DISPLAY_SETTINGS_MAX_ATTEMPTS} times while the database is locked
  # and then raises; the cached and the stored value both stay as they were.
  #
  # @param val [#to_i] the desired retention limit
  # @return [void]
  # @raise [SQLite3::BusyException] when the database is still locked after the last attempt
  #
  # @example Set retention to 50 files in-game
  #   ;e Lich.max_debug_logs = 50
  #
  # @see Lich.max_debug_logs
  # @see Lich.cleanup_debug_logs
  def Lich.max_debug_logs=(val)
    limit = [val.to_i, MAX_DEBUG_LOGS_MINIMUM].max
    @max_debug_logs_mutex.synchronize do
      # nil until the outcome is known: true once saved and cached, false when
      # the database stayed busy and nothing was stored.
      saved = nil
      begin
        with_display_settings_retry do
          Lich.db.execute("INSERT OR REPLACE INTO lich_settings(name,value) values('max_debug_logs',?);", [limit.to_s.encode('UTF-8')])
        end
        @@max_debug_logs = limit
        saved = true
      rescue SQLite3::BusyException
        saved = false
        raise
      ensure
        # Any other way out (another database error, or the thread was killed
        # or timed out part way) leaves it unknown whether the row was
        # written, so the next read loads the stored value.
        @@max_debug_logs = nil if saved.nil?
      end
    end
  end

  # Removes old debug log files from +temp_dir+, keeping at most
  # {Lich.max_debug_logs} files. Files are sorted lexicographically by name
  # (which encodes a timestamp), so the most recent files are retained.
  #
  # This method is called once during Lich startup (in +init.rb+) after the
  # database has been initialized. If the retention limit cannot be read, it
  # logs that and deletes nothing.
  #
  # @param temp_dir [String] the directory containing debug log files
  # @return [void]
  #
  # @see Lich.max_debug_logs
  def Lich.cleanup_debug_logs(temp_dir)
    pattern = /^debug(?:-\d+)+\.log$/
    candidates = Dir.entries(temp_dir).select { |fn| fn.match?(pattern) }
    limit = begin
      Lich.max_debug_logs
    rescue SQLite3::Exception => e
      # Without the saved limit there is no telling how many files the user
      # wants kept, so nothing is deleted this time.
      Lich.log "error: debug log cleanup skipped, could not read the retention limit: #{e.message}"
      return
    end
    return if candidates.length <= limit

    candidates.sort.reverse[limit..-1].each do |old_file|
      begin
        File.delete(File.join(temp_dir, old_file))
      rescue
        Lich.log "error: #{$!}\n\t#{$!.backtrace.join("\n\t")}"
      end
    end
  end
end
