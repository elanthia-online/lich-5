# frozen_string_literal: true

require File.join(LIB_DIR, 'common', 'client_commands.rb')

# The built-in ;command table, registered in match order.
#
# REGISTRATION ORDER IS MATCH ORDER. Several patterns overlap and the narrower
# one is only reachable because it is registered first; the module doc in
# client_commands.rb lists the pairs, and spec/lib/do_client_spec.rb pins them.
# Append freely, reorder only with a reason.
#
# Each body is a transcription of the corresponding branch of the if/elsif
# chain that used to live in do_client, with two mechanical changes: captures
# come from the handler's MatchData argument rather than $1/$2, and the six
# uniform display toggles are driven from a table instead of six near-identical
# bodies.
module Lich
  module Common
    module ClientCommands
      define do
        # ---- script control ---------------------------------------------

        command(/^k$|^kill$|^stop$/) do |_m, cmd|
          if Script.running.empty?
            respond '--- Lich: no scripts to kill'
          else
            kill_from_client(Script.running.last, cmd)
          end
        end

        command(/^p$|^pause$/) do
          if (s = Script.running.reverse.find { |s_check| !s_check.paused? })
            s.pause
          else
            respond '--- Lich: no scripts to pause'
          end
        end

        command(/^u$|^unpause$/) do
          # Skip a child its paused parent is holding: unpausing the parent
          # restores the child, while unpausing the child alone would leave
          # it running without its parent.
          paused = Script.running.reverse.select(&:paused?)
          if (s = paused.find { |s_check| !s_check.paused_by_parent? } || paused.first)
            s.unpause
          else
            respond '--- Lich: no scripts to unpause'
          end
        end

        command(/^ka$|^kill\s?all$|^stop\s?all$/) do
          respond('--- Lich: no scripts to kill') if Script.kill_all.zero?
        end

        command(/^kd$/) do
          respond('--- Lich: no scripts to kill') if Script.kill_all(:force => true).zero?
        end

        command(/^pa$|^pause\s?all$/) do
          targets = Script.running.find_all { |s| !s.paused? && !s.no_pause_all }
          # Pausing a parent pauses its children too; skip those.
          targets.each { |s| s.pause unless s.paused? }
          respond('--- Lich: no scripts to pause') if targets.empty?
        end

        command(/^ua$|^unpause\s?all$/) do
          targets = Script.running.find_all { |s| s.paused? && !s.no_pause_all }
          # Unpausing a parent unpauses the children it paused; skip those.
          targets.each { |s| s.unpause if s.paused? }
          respond('--- Lich: no scripts to unpause') if targets.empty?
        end

        # ;kill/;pause/;unpause <name>. Resolution order is exact-then-prefix,
        # each across running before hidden, which is what lets ";kill alpha"
        # find a running "alphabet".
        command(/^(k|kill|stop|p|pause|u|unpause)\s(.+)/) do |m, cmd|
          action = m[1]
          target = m[2]
          script = Script.running.find { |s| s.name == target } ||
                   Script.hidden.find { |s| s.name == target }
          if script.nil?
            prefix = user_regexp(target, prefix: '^', options: Regexp::IGNORECASE) or next
            script = Script.running.find { |s| s.name =~ prefix } ||
                     Script.hidden.find { |s| s.name =~ prefix }
          end
          if script.nil?
            respond "--- Lich: #{target} does not appear to be running! " \
                    "Use '#{$clean_lich_char}list' or '#{$clean_lich_char}listall' to see what's active."
          elsif action =~ /^(?:k|kill|stop)$/
            kill_from_client(script, cmd)
          elsif action =~ /^(?:p|pause)$/
            script.pause
          elsif action =~ /^(?:u|unpause)$/
            script.unpause
          end
        end

        # ---- listing ----------------------------------------------------

        command(/^list\s?(?:all)?$|^l(?:a)?$/i) do |m|
          list = m[0] =~ /a(?:ll)?/i ? Script.running + Script.hidden : Script.running
          if list.empty?
            respond '--- Lich: no active scripts'
          else
            respond "--- Lich: #{list.collect { |a| a.paused? ? "#{a.name} (paused)" : a.name }.join(', ')}"
          end
        end

        # ---- starting scripts -------------------------------------------

        # One entry, not two: the args form is tried inside the handler, which
        # is how the original nested it. Splitting it into two registrations
        # would work only while the args form stayed registered first.
        command(/^force\s+[^\s]+/) do |_m, cmd|
          if (with_args = cmd.match(/^force\s+([^\s]+)\s+(.+)$/))
            Script.start(with_args[1], with_args[2], :force => true)
          elsif (bare = cmd.match(/^force\s+([^\s]+)/))
            Script.start(bare[1], :force => true)
          end
        end

        # ---- sending to scripts -----------------------------------------

        command(/^send |^s /) do |_m, cmd|
          if cmd.split[1] == 'to'
            name = cmd.split[2].chomp.strip
            pool = Script.running + Script.hidden
            script = pool.find { |scr| scr.name == name }
            if script.nil?
              prefix = user_regexp(name, prefix: '^', options: Regexp::IGNORECASE) or next
              script = pool.find { |scr| scr.name =~ prefix }
            end
            if script
              msg = cmd.split[3..-1].join(' ').chomp
              if script.want_downstream
                script.downstream_buffer.push(msg)
              else
                script.unique_buffer.push(msg)
              end
              respond "--- sent to '#{script.name}': #{msg}"
            else
              respond "--- Lich: '#{name}' does not match any active script!"
            end
          elsif Script.running.empty? && Script.hidden.empty?
            respond('--- Lich: no active scripts to send to.')
          else
            msg = cmd.split[1..-1].join(' ').chomp
            respond("--- sent: #{msg}")
            Script.new_downstream(msg)
          end
        end

        # ---- exec -------------------------------------------------------

        # Registered in the original chain's order. These two do NOT overlap:
        # the exec pattern needs a space (or "q" then a space) right after
        # e/exec, so "en job code" and "execname job code" miss it entirely.
        # Either order works; keeping the original avoids implying a
        # constraint that is not there.
        command(/^(?:exec|e)(q)? (.+)$/) do |m|
          ExecScript.start(m[2], { :quiet => m[1] })
        end

        command(/^(?:execname|en) ([\w\d-]+) (.+)$/) do |m|
          ExecScript.start(m[2], { :name => m[1] })
        end

        # ---- trust ------------------------------------------------------

        # Trust only ever worked on the Ruby 2.0-2.2 $SAFE model; every
        # supported Ruby answers with the unavailable message. Kept verbatim.
        command(/^trust\s+(.*)/i) do |m|
          script_name = m[1]
          if RUBY_VERSION =~ /^2\.[012]\./
            if File.exist?("#{SCRIPT_DIR}/#{script_name}.lic")
              if Script.trust(script_name)
                respond "--- Lich: '#{script_name}' is now a trusted script."
              else
                respond "--- Lich: '#{script_name}' is already trusted."
              end
            else
              respond "--- Lich: could not find script: #{script_name}"
            end
          else
            respond "--- Lich: this feature isn't available in this version of Ruby "
          end
        end

        command(/^(?:dis|un)trust\s+(.*)/i) do |m|
          script_name = m[1]
          if RUBY_VERSION =~ /^2\.[012]\./
            if Script.distrust(script_name)
              respond "--- Lich: '#{script_name}' is no longer a trusted script."
            else
              respond "--- Lich: '#{script_name}' was not found in the trusted script list."
            end
          else
            respond "--- Lich: this feature isn't available in this version of Ruby "
          end
        end

        # Position matches the original chain. Not an ordering constraint:
        # /^list\s?(?:all)?$|^l(?:a)?$/ matches neither "lt" nor "list
        # trusted", so this is reachable wherever it sits.
        command(/^list\s?(?:un)?trust(?:ed)?$|^lt$/i) do
          if RUBY_VERSION =~ /^2\.[012]\./
            list = Script.list_trusted
            if list.empty?
              respond '--- Lich: no scripts are trusted'
            else
              respond "--- Lich: trusted scripts: #{list.join(', ')}"
            end
          else
            respond "--- Lich: this feature isn't available in this version of Ruby "
          end
        end

        # ---- settings ---------------------------------------------------

        # Retry once after contention, then fail visibly and release dispatch.
        # Each attempt uses Lich.db's configured busy timeout (5000 ms by
        # default), with a 100 ms pause before the second attempt. The default
        # SQLite wait budget is about 10.1 seconds; lock queueing and execution
        # time are additional. A final busy result intentionally fails visibly.
        command(/^set\s(.+)\s(on|off)/) do |m|
          max_attempts = 2
          toggle_var = m[1]
          set_state = m[2]
          did_something = false
          attempts = 0
          begin
            attempts += 1
            Lich.db.execute('INSERT OR REPLACE INTO lich_settings(name,value) values(?,?);',
                            [toggle_var.to_s.encode('UTF-8'), set_state.to_s.encode('UTF-8')])
            did_something = true
          rescue SQLite3::BusyException
            if attempts < max_attempts
              sleep 0.1
              retry
            end
            respond("--- Lich: could not set toggle #{toggle_var}: database is busy; try again.")
          end
          respond("--- Lich: toggle #{toggle_var} set #{set_state}") if did_something
        end

        command(/^hmr\s+(?<pattern>.*)/i) do |m|
          pattern = user_regexp(m[:pattern]) or next
          HMR.reload(pattern)
        rescue ArgumentError
          respond "--- Lich: error: #{$!}\n\t#{$!.backtrace[0..1].join("\n\t")}"
          Lich.log "error: #{$!}\n\t#{$!.backtrace.join("\n\t")}"
        end

        # ---- infomon (GemStone) -----------------------------------------

        command(/^infomon sync/i, game: :gs) do
          ExecScript.start('Infomon.sync', { :quiet => true })
        end

        command(/^infomon (?:reset|redo)!?/i, game: :gs) do
          ExecScript.start('Infomon.redo!', { :quiet => true })
        end

        # The capture is moved inside the group so it no longer includes the
        # leading space. The old pattern captured " full" and compared it
        # against 'full', so ";infomon show full" always printed the filtered
        # listing instead of the complete one (Infomon.show(full) keeps the
        # zero-valued rows). Fixed here rather than carried over: a one-token
        # typo, and preserving it would have meant preserving a command that
        # silently ignored its only argument.
        # Downcased because the pattern is case-insensitive: without it
        # ";infomon show FULL" would match and then fail the comparison,
        # which is the same shape of bug one level down.
        command(/^infomon show(?: (full))?/i, game: :gs) do |m|
          Infomon.show(m[1]&.downcase == 'full')
        end

        command(/^infomon effects?(?: (true|false))?/i, game: :gs) do |m|
          new_value = ClientCommands.toggle_value(Infomon.get_bool('infomon.show_durations'), m[1])
          respond "Changing Infomon's effect duration showing to #{new_value}"
          Infomon.set('infomon.show_durations', new_value)
        end

        command(/^sk\b(?: (add|rm|list|help)(?: ([\d\s]+))?)?/i, game: :gs) do |m|
          SK.main(m[1], m[2])
        end

        # ---- display ----------------------------------------------------

        # Persist before announcing changes or starting/stopping the monitor.
        # Strict reads raise on cold-cache contention; failed writes also raise,
        # so assignment expressions need no return checks.
        command(/^display flaguid(?: (true|false))?/i, game: :dr) do |m|
          current = Lich.with_strict_display_reads { Lich.hide_uid_flag }
          new_value = ClientCommands.toggle_value(current, m[1])
          Lich.hide_uid_flag = new_value
          respond "Changing Lich to NOT display Room Title RealIDs while FLAG ShowRoomID ON to #{new_value}"
          respond 'Note: this toggle is largely unnecessary now that room UIDs come from the <nav> tag. ' \
                  "To hide the game's inline RealIDs, you can simply 'flag showroomid off'."
        rescue SQLite3::Exception => e
          respond "--- Lich: could not update display settings: #{e.message}"
        end

        command(/^display descflag(?: (true|false|on|off))?$/i, game: :dr) do |m|
          current = Lich.with_strict_display_reads { Lich.follow_description_flag }
          new_value = ClientCommands.toggle_value(current, m[1])
          Lich.follow_description_flag = new_value
          respond "Changing Lich to hide the room description while FLAG DESCRIPTION is OFF to #{new_value}"
        rescue SQLite3::Exception => e
          respond "--- Lich: could not update display settings: #{e.message}"
        end

        # The uniform toggles, in the positions the chain had them (the later
        # scriptwindow last). ;display roomid
        # (DR) is registered between uid and exits to keep its original place.
        DISPLAY_TOGGLES.each_with_index do |(word, accessor, description), index|
          command(/^display #{word}(?: (true|false))?/i) do |m|
            current = Lich.with_strict_display_reads { Lich.public_send(accessor) }
            new_value = ClientCommands.toggle_value(current, m[1])
            Lich.public_send("#{accessor}=", new_value)
            respond "Changing Lich to display #{description} to #{new_value}"
          rescue SQLite3::Exception => e
            respond "--- Lich: could not update display settings: #{e.message}"
          end

          next unless index == 1 # after uid, before exits

          command(/^display roomid(?:\s+(title|line|both))?/i, game: :dr) do |m|
            requested = m[1]&.downcase
            if requested.nil?
              current = Lich.with_strict_display_reads { Lich.display_roomid_location }
              respond "DragonRealms room id / RealID display placement is currently: #{current}"
              respond 'Usage: ;display roomid <title|line|both>  (title = in the room name line, ' \
                      'line = a Room Number line below the room, both = both places)'
            else
              Lich.display_roomid_location = requested
              respond "Changing DragonRealms room id / RealID display placement to #{Lich.display_roomid_location}"
            end
          rescue SQLite3::Exception => e
            action = requested.nil? ? 'read' : 'update'
            respond "--- Lich: could not #{action} display settings: #{e.message}"
          end
        end

        command(/^display expgains?(?: (?<toggle>true|false|on|off))?$/i, game: :dr) do |m|
          if running?('exp-monitor')
            respond 'Error: exp-monitor.lic script is currently running'
            respond "Stop it first with: #{$clean_lich_char}kill exp-monitor"
          else
            current = Lich.with_strict_display_reads { Lich.display_expgains }
            new_value = ClientCommands.toggle_value(current, m[:toggle])
            Lich.display_expgains = new_value
            if new_value
              respond 'Enabling real-time experience gain reporting'
              DRExpMonitor.start
            else
              respond 'Disabling real-time experience gain reporting'
              DRExpMonitor.stop
            end
          end
        rescue SQLite3::Exception => e
          respond "--- Lich: could not update display settings: #{e.message}"
        end

        command(/^display inlineexp(?: (?<toggle>true|false|on|off))?$/i, game: :dr) do |m|
          new_value = ClientCommands.toggle_value(DRExpMonitor.inline_display?, m[:toggle])
          DRExpMonitor.inline_display = new_value
          if new_value
            respond 'Enabling inline experience display (gained ranks shown in exp window)'
          else
            respond 'Disabling inline experience display'
          end
        end

        command(/^display exp-status$/i, game: :dr) do
          expgains = Lich.with_strict_display_reads { Lich.display_expgains }
          respond
          respond 'DragonRealms Experience Monitor Status:'
          respond "  expgains:   #{expgains ? 'ON' : 'OFF'}  (real-time gain messages)"
          respond "  inlineexp:  #{DRExpMonitor.inline_display? ? 'ON' : 'OFF'}  (cumulative gains in EXP window)"
          respond "  reporter:   #{DRExpMonitor.active? ? 'RUNNING' : 'STOPPED'}"
          respond
          respond 'Commands:'
          respond "  #{$clean_lich_char}display expgains [on|off]    toggle gain messages"
          respond "  #{$clean_lich_char}display inlineexp [on|off]   toggle inline display"
          respond
        rescue SQLite3::Exception => e
          respond "--- Lich: could not read display settings: #{e.message}"
        end

        # ---- script debug logs ------------------------------------------

        # ;scriptlog <script> [on|off|true|false]: a running script's own debug
        # log (Script#debug_log=), whether or not the script uses that API
        # itself, so a user can be asked for a transcript of any script. With
        # no state it reports whether one is open. Not ;debuglog: that word is
        # ;debuglogs, Lich's own debug log retention. Name resolution is the
        # ;kill <name> order: exact, then prefix, each running before hidden.
        command(/^scriptlog\s+(?<name>\S+)(?:\s+(?<state>\S+))?\s*$/i) do |m|
          state = m[:state]&.downcase
          unless state.nil? || %w[on off true false].include?(state)
            respond "--- Lich: usage: #{$clean_lich_char}scriptlog <script name> [on|off]"
            next
          end
          target = m[:name]
          script = Script.running.find { |s| s.name == target } ||
                   Script.hidden.find { |s| s.name == target }
          if script.nil?
            prefix = user_regexp(target, prefix: '^', options: Regexp::IGNORECASE) or next
            script = Script.running.find { |s| s.name =~ prefix } ||
                     Script.hidden.find { |s| s.name =~ prefix }
          end
          if script.nil?
            respond "--- Lich: #{target} does not appear to be running! " \
                    "Use '#{$clean_lich_char}list' or '#{$clean_lich_char}listall' to see what's active."
          elsif state.nil?
            if script.debug_log?
              respond "--- Lich: #{script.name} is logging to #{script.debug_log_path}"
            else
              respond "--- Lich: #{script.name} has no debug log open; its logs go to #{script.debug_log_dir}"
            end
          elsif %w[on true].include?(state)
            script.debug_log = true
            if script.debug_log?
              respond "--- Lich: debug log on for #{script.name}: #{script.debug_log_path}"
            else
              respond "--- Lich: could not open a debug log for #{script.name}; see the Lich log"
            end
          else
            path = script.debug_log_path
            script.debug_log = false
            if path
              respond "--- Lich: debug log off for #{script.name}: #{path}"
            else
              respond "--- Lich: #{script.name} had no debug log open"
            end
          end
        end

        # Bare ;scriptlog: usage, rather than trying to start a script by that name.
        command(/^scriptlog$/i) do
          respond "--- Lich: usage: #{$clean_lich_char}scriptlog <script name> [on|off]"
        end

        # ---- debug logs -------------------------------------------------

        # These three MUST keep this order: numeric form, then exact bare form,
        # then the \b catch that reports anything else as an invalid argument.
        command(/^debuglogs?\s+(?<val>\d+)$/i) do |m|
          Lich.max_debug_logs = m[:val].to_i
          respond "--- Lich: debug log retention set to #{Lich.max_debug_logs} files"
        rescue SQLite3::Exception => e
          respond "--- Lich: could not update debug log retention: #{e.message}"
        end

        command(/^debuglogs?$/i) do
          # Read before the first line goes out, so a failed read shows only
          # the error and not half of the report.
          limit = Lich.max_debug_logs
          respond
          respond '--- Lich: Debug Log Retention ---'
          respond "  Current limit:  #{limit} files"
          respond "  Default:        #{Lich::MAX_DEBUG_LOGS_DEFAULT} files"
          respond
          respond 'Usage:'
          respond "  #{$clean_lich_char}debuglogs            show current setting"
          respond "  #{$clean_lich_char}debuglogs <number>   set retention limit"
          respond
        rescue SQLite3::Exception => e
          respond "--- Lich: could not read debug log retention: #{e.message}"
        end

        command(/^debuglogs?\b/i) do
          respond "--- Lich: invalid argument. Usage: #{$clean_lich_char}debuglogs [number]"
        end

        # ---- update -----------------------------------------------------

        # The argument form MUST stay ahead of the bare form, which answers
        # --help and would otherwise swallow every argument.
        command(/^(?:lich5-update|l5u)\s+(.*)/i) do |m|
          Lich::Util::Update.request(m[1].dup)
        end

        command(/^(?:lich5-update|l5u)/i) do
          Lich::Util::Update.request('--help')
        end

        # ---- banks ------------------------------------------------------

        command(/^banks$/, game: :gs) do
          Game._puts '<c>bank account'
          $_CLIENTBUFFER_.push '<c>bank account'
        end

        command(/^banks(?: (all|reset|reset all))?$/i, game: :dr) do |m|
          case m[1]&.downcase
          when 'all'       then Lich::DragonRealms::DRBanking.display_banks_all
          when 'reset'     then Lich::DragonRealms::DRBanking.reset_character!
          when 'reset all' then Lich::DragonRealms::DRBanking.reset_all!
          else                  Lich::DragonRealms::DRBanking.display_banks
          end
        end

        command(/^magic$/, game: :gs) { Effects.display }

        # ---- help -------------------------------------------------------

        command(/^help$/i) { ClientCommands.help }
      end
    end
  end
end
