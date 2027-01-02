# frozen_string_literal: true

module Lich
  module Common
    class WebUILauncher
      private

      # Composes the existing account-management tabs and their captured forms.
      # @param ui [WebUI::TreeBuilder] builder receiving this presentation family
      # @param state [Hash] captured credential-free presentation state
      # @return [void] authors the existing nested account tabs
      # @api private
      def render_accounts(ui, state)
        launcher = self
        tabs = ui.tabs(key: 'account-management-tabs', names: ACCOUNT_TABS, selected: 0, presentation_role: :inset,
                       on: { select: ->(_event) {} }) do
          stack(slot: 'Accounts', key: 'accounts-list-panel') { launcher.__send__(:render_accounts_list, self, state) }
          stack(slot: 'Add Character', key: 'add-character-panel') { launcher.__send__(:render_character_form, self, state) }
          stack(slot: 'Add Account', key: 'add-account-panel') { launcher.__send__(:render_account_form, self, state) }
          stack(slot: 'Encryption Management', key: 'encryption-panel') { launcher.__send__(:render_encryption, self, state) }
        end
        @account_tabs_cid = tabs.cid
      end

      # Orders Accounts rows for a chosen sort. Every account's rows stay together:
      # the Account column orders the accounts, and the Character or Game column
      # orders the rows inside each account. No chosen sort keeps the given order.
      # @param rows [Array<Hash>] table rows with string-keyed :cells
      # @param sort [Hash, nil] :column and :direction strings
      # @return [Array<Hash>] rows in display order
      # @api private
      def account_rows_in_order(rows, sort)
        return rows unless sort

        cell = ->(row, column) { row[:cells][column].to_s.downcase }
        column = sort[:column]
        sign = sort[:direction] == 'desc' ? -1 : 1
        rows.each_with_index.sort do |(left, left_index), (right, right_index)|
          accounts = cell.call(left, 'account') <=> cell.call(right, 'account')
          next accounts * (column == 'account' ? sign : 1) unless accounts.zero?

          within = column == 'account' ? 0 : (cell.call(left, column) <=> cell.call(right, column)) * sign
          within = cell.call(left, 'character') <=> cell.call(right, 'character') if within.zero?
          within.zero? ? left_index <=> right_index : within
        end.map(&:first)
      end

      # Builds saved-account rows and their selected-record actions.
      # @param ui [WebUI::TreeBuilder] builder receiving this presentation family
      # @param state [Hash] captured credential-free presentation state
      # @return [void] authors the account table and its actions
      # @api private
      def render_accounts_list(ui, state)
        launcher = self
        rows = state[:entries].map do |entry|
          { key: entry.key, cells: { 'account' => entry.user_id, 'character' => entry.char_name,
                                     'game' => entry.game_code, 'frontend' => display_frontend(entry),
                                     'favorite' => entry.favorite ? 'Yes' : 'No' } }
        end
        # An account whose characters were all removed still exists; its row keeps
        # Remove Account and Change Password reachable.
        state[:accounts].reject { |account| state[:entries].any? { |entry| entry.user_id == account } }.each do |account|
          rows << { key: Catalog.account_key(account), cells: { 'account' => account, 'character' => '(no characters)',
                                                                'game' => '-', 'frontend' => '-', 'favorite' => '-' } }
        end
        account_selected = !state[:draft_entry_key].nil? || rows.any? { |row| row[:key] == state[:draft_account_key] }
        sort = state[:accounts_sort]
        rows = account_rows_in_order(rows, sort)
        # The launcher orders the rows itself (sort_mode :model) so an account's
        # characters stay together, as they did in the GTK Account Manager.
        table_props = { key: 'accounts-table', sortable: true, sort_mode: :model, columns: [
          { key: 'account', label: 'Account', sortable: true }, { key: 'character', label: 'Character', sortable: true },
          { key: 'game', label: 'Game', sortable: true }, { key: 'frontend', label: 'Frontend' },
          { key: 'favorite', label: 'Favorite' },
        ], rows: rows, selection: :single, selected: Array(state[:draft_entry_key] || state[:draft_account_key]),
                        on: { selection_change: ->(event) { launcher.select_managed_entry(event) },
                              sort_change: ->(event) { launcher.accounts_sort_changed(event) } } }
        table_props[:sort] = { column: sort[:column], direction: sort[:direction].to_sym } if sort
        accounts_table = nil
        ui.group(label: 'Saved Accounts and Characters', key: 'accounts-table-section') do
          accounts_table = table(**table_props)
          columns(count: 5, weights: [1, 1, 1, 1, 1]) do
            button(slot: '0', key: 'accounts-refresh', label: 'Refresh', on: { activate: ->(_event) { launcher.refresh_catalog } })
            button(slot: '1', key: 'accounts-edit', label: 'Edit Character', disabled: state[:draft_entry_key].nil?,
                   on: { activate: ->(event) { launcher.begin_edit(event) } })
            button(slot: '2', key: 'accounts-remove-character', label: 'Remove Character', variant: :danger,
                   disabled: state[:draft_entry_key].nil?, on: { activate: ->(event) { launcher.remove_selected_entry(event) } })
            button(slot: '3', key: 'accounts-remove-account', label: 'Remove Account', variant: :danger,
                   disabled: !account_selected, on: { activate: ->(event) { launcher.remove_selected_account(event) } })
            button(slot: '4', key: 'accounts-change-password', label: 'Change Password',
                   disabled: !account_selected, on: { activate: ->(event) { launcher.begin_change_password(event) } })
          end
          busy = state[:active].include?(:generator) || state[:active].include?(:refresh_characters)
          columns(count: 2, weights: [1, 1]) do
            button(slot: '0', key: 'accounts-create-character', label: 'Create Character...',
                   disabled: !account_selected || busy, on: { activate: ->(event) { launcher.begin_create_character(event) } })
            button(slot: '1', key: 'accounts-refresh-characters', label: 'Refresh Characters...',
                   disabled: !account_selected || busy, on: { activate: ->(event) { launcher.begin_refresh_characters(event) } })
          end
        end
        @accounts_table_cid = accounts_table.cid
      end
    end
  end
end
