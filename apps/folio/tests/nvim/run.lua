-- Runs each case of a file in Neovim and writes what came of it (src/core/compare_main.zig).
-- In:  hex(text) SPACE hex(keys, as <Esc> notation), one case a line.
-- Out: hex(text) row column mode hex(register) register-type anchor-row anchor-column, from 0.
local api = vim.api
local cases, out = arg[1], arg[2]
local function unhex(s) return (s:gsub("..", function(h) return string.char(tonumber(h, 16)) end)) end
local function hex(s) return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end
-- The settings that make up Folio's kept differences, and nothing on screen to wait for.
vim.o.autoindent, vim.o.copyindent, vim.o.smarttab = true, true, false
vim.o.ignorecase, vim.o.smartcase, vim.o.hidden = true, true, true
vim.o.swapfile, vim.o.belloff, vim.o.more, vim.o.shortmess = false, "all", false, "aoOtTIcFsWS"
vim.o.showmode, vim.o.ruler, vim.o.report = false, false, 99999
vim.o.messagesopt = "wait:0,history:1"
vim.o.clipboard, vim.o.wrapscan, vim.o.foldenable = "", true, false
local esc = api.nvim_replace_termcodes("<Esc>", true, true, true)
local results = {}
-- With `silent!` an error doesn't drop the keys after it, nor wait for Enter: as slow typing has it.
local function feed(keys)
  vim.g.keys = keys
  vim.cmd('silent! call feedkeys(g:keys, "xt")')
end
for case in io.lines(cases) do
  local text, keys = case:match("^(%x*) (%x*)$")
  text, keys = unhex(text), unhex(keys)
  vim.cmd("enew!")
  vim.bo.bufhidden = "wipe"
  vim.bo.undolevels = -1
  api.nvim_buf_set_lines(0, 0, -1, true, vim.split(text, "\n", { plain = true }))
  vim.bo.undolevels = 1000
  vim.fn.setreg("0", "R-r", "v")
  vim.fn.setreg('"', "R-r", "v")
  vim.fn.setreg("/", "")
  vim.fn.setcharsearch({ char = "", forward = 1, ["until"] = 0 })
  api.nvim_win_set_cursor(0, { 1, 0 })
  -- What `.` and Ctrl+R would do is the same at every start.
  feed("ia" .. esc .. "u0")
  feed(api.nvim_replace_termcodes(keys, true, true, true))
  local mode = api.nvim_get_mode().mode
  local at = api.nvim_win_get_cursor(0)
  local v = vim.fn.getpos("v")
  results[#results + 1] = table.concat({
    hex(table.concat(api.nvim_buf_get_lines(0, 0, -1, true), "\n")) .. "-", at[1] - 1, at[2], mode,
    hex(vim.fn.getreg('"')) .. "-", vim.fn.getregtype('"') .. "-", v[2] - 1, v[3] - 1,
  }, " ")
  if mode ~= "n" then feed(esc .. esc) end
end
local f = assert(io.open(out, "w"))
f:write(table.concat(results, "\n"), "\n")
f:close()
