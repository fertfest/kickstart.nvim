-- Regression test for https://github.com/nvim-lua/kickstart.nvim/issues/1297
-- Fixed in https://github.com/nvim-lua/kickstart.nvim/pull/1298
--
-- The bug: mason.nvim's setup() was being called twice:
--   1. Once via `{ 'williamboman/mason.nvim', config = true }` in the dependency spec
--   2. Once explicitly via `require('mason').setup()` in nvim-lspconfig's config function
--
-- Calling setup twice caused PATH corruption — mason's bin dir could be both
-- appended AND prepended, leading to unpredictable tool resolution.
--
-- The fix: use `opts = {}` in the dependency spec (which still calls setup once)
-- and remove the explicit `require('mason').setup()` call.
--
-- Usage:
--   nvim --headless -u NONE -c 'luafile tests/mason_setup_regression_test.lua'

local passed = 0
local failed = 0

--- Simple test helper
local function assert_true(condition, message)
  if condition then
    passed = passed + 1
    print('  PASS: ' .. message)
  else
    failed = failed + 1
    print('  FAIL: ' .. message)
  end
end

--- Create a mock mason module that tracks setup() calls and simulates PATH side-effects.
--- This mirrors how the real mason.nvim prepends its bin directory to PATH on each setup() call.
local function create_mock_mason()
  local mock = {
    setup_count = 0,
    setup_calls = {},
  }

  function mock.setup(opts)
    mock.setup_count = mock.setup_count + 1
    table.insert(mock.setup_calls, opts or {})

    -- Simulate mason's real behavior: prepend its bin dir to PATH on each setup() call.
    -- This is the root cause of the bug — a second setup() call duplicates the PATH entry.
    local mason_bin = '/fake/mason/bin'
    local current_path = vim.env.PATH or ''
    vim.env.PATH = mason_bin .. ':' .. current_path
  end

  return mock
end

--- Count how many times a pattern appears in a string
local function count_occurrences(str, pattern)
  local count = 0
  for _ in str:gmatch(pattern) do
    count = count + 1
  end
  return count
end

--- Read a file and return its contents as a string
local function read_file(path)
  local f = io.open(path, 'r')
  if not f then
    return nil
  end
  local content = f:read '*a'
  f:close()
  return content
end

print '============================================='
print 'Regression test: mason.nvim double-setup bug'
print '(issue #1297, fixed in PR #1298)'
print '============================================='
print ''

-- Save and restore PATH around each test
local original_path = vim.env.PATH

--
-- Test 1: Reproduce the bug — calling setup() twice duplicates PATH entries
--
print '[Test 1] Calling setup() twice duplicates mason bin in PATH (reproduces bug)'

vim.env.PATH = original_path
local mason_buggy = create_mock_mason()

-- Simulate the old buggy behavior: two setup() calls
mason_buggy.setup {}
mason_buggy.setup()

assert_true(mason_buggy.setup_count == 2, 'setup() was called exactly twice')

local mason_bin_count = count_occurrences(vim.env.PATH, '/fake/mason/bin')
assert_true(mason_bin_count >= 2, 'mason bin dir appears multiple times in PATH (bug reproduced): found ' .. mason_bin_count .. ' occurrence(s)')

-- Restore PATH
vim.env.PATH = original_path
print ''

--
-- Test 2: Verify the fix — calling setup() once keeps PATH clean
--
print '[Test 2] Calling setup() once keeps PATH clean (verifies fix)'

vim.env.PATH = original_path
local mason_fixed = create_mock_mason()

-- Simulate the fixed behavior: single setup() call (via opts = {})
mason_fixed.setup {}

assert_true(mason_fixed.setup_count == 1, 'setup() was called exactly once')

local mason_bin_count_fixed = count_occurrences(vim.env.PATH, '/fake/mason/bin')
assert_true(mason_bin_count_fixed == 1, 'mason bin dir appears exactly once in PATH: found ' .. mason_bin_count_fixed .. ' occurrence(s)')

-- Restore PATH
vim.env.PATH = original_path
print ''

--
-- Test 3: Static analysis — init.lua must not contain explicit require('mason').setup()
--
print "[Test 3] init.lua must not call require('mason').setup() explicitly"

local init_content = read_file 'init.lua'
if init_content == nil then
  -- Try from the repo root (in case cwd is different)
  local script_dir = debug.getinfo(1, 'S').source:match '@?(.*/)' or './'
  init_content = read_file(script_dir .. '../init.lua')
end

if init_content then
  -- Check that there is no explicit require('mason').setup() call (the old buggy pattern).
  -- We match both single and double quotes, with optional whitespace.
  local has_explicit_setup = init_content:find 'require%s*%(%s*[\'"]mason[\'"]%s*%)%s*%.%s*setup%s*%(' ~= nil

  -- Also check for standalone `require('mason').setup()` that is NOT inside a comment
  local explicit_setup_in_code = false
  for line in init_content:gmatch '[^\r\n]+' do
    local stripped = line:match '^%s*(.*)'
    if stripped and not stripped:match '^%-%-' then
      if stripped:find 'require%s*%(%s*[\'"]mason[\'"]%s*%)%s*%.%s*setup%s*%(' then
        explicit_setup_in_code = true
        break
      end
    end
  end

  assert_true(not explicit_setup_in_code, "no uncommented require('mason').setup() call found in init.lua")

  -- Verify the fix pattern is present: mason.nvim uses opts = {} in the dependency spec
  local has_opts_pattern = init_content:find 'williamboman/mason%.nvim.*opts%s*=%s*{}' ~= nil
  assert_true(has_opts_pattern, "mason.nvim dependency uses 'opts = {}' pattern (correct fix)")
else
  failed = failed + 1
  print '  FAIL: could not read init.lua for static analysis'
end

print ''

--
-- Test 4: Verify that double setup causes different PATH state than single setup
--
print '[Test 4] Double setup produces different PATH state than single setup'

-- Single setup
vim.env.PATH = '/usr/bin:/usr/local/bin'
local mason_single = create_mock_mason()
mason_single.setup {}
local path_after_single = vim.env.PATH

-- Double setup
vim.env.PATH = '/usr/bin:/usr/local/bin'
local mason_double = create_mock_mason()
mason_double.setup {}
mason_double.setup {}
local path_after_double = vim.env.PATH

assert_true(path_after_single ~= path_after_double, 'single vs double setup produce different PATH values')
assert_true(#path_after_double > #path_after_single, 'double setup PATH is longer due to duplication')

-- Restore PATH
vim.env.PATH = original_path
print ''

--
-- Summary
--
print '============================================='
print('Results: ' .. passed .. ' passed, ' .. failed .. ' failed')
print '============================================='

-- Use os.exit for broad Neovim version compatibility (vim.cmd 'cquit' may not
-- flush stdout in older builds, and the -l flag is only available in v0.9+).
if failed > 0 then
  os.exit(1)
else
  os.exit(0)
end
