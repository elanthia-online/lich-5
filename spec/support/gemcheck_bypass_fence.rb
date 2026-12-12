# frozen_string_literal: true

# A developer shell may set LICH_BYPASS_GEMCHECK (see GemCheck.bypass_requested?),
# which would make every spec of the normal gem check and init.rb repair paths
# take the bypass. Specs of the bypass set the variable or the flag themselves.
ENV.delete('LICH_BYPASS_GEMCHECK')
