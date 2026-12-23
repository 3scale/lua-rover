local _M = require('rover.lock')
local rover_rockspec = require('rover.rockspec')
local queries = require('luarocks.queries')

describe('lock', function()
  describe('.parse_line', function()
    it('dependency with version', function()
      local dep = _M.parse_line('argparse 0.5.0-1')
      assert.same({ }, dep.source)
    end)

    it('dependency and empty hash', function()
      local dep = _M.parse_line('argparse 0.5.0-1|')
      assert.same({ hash = '' }, dep.source)
    end)

    it('dependency and hash', function()
      local dep = _M.parse_line('argparse 0.5.0-1|foobar')
      assert.same({ hash = 'foobar' }, dep.source)
    end)

    it('dependency, empty hash and a group', function()
      local dep = _M.parse_line('argparse 0.5.0-1||production')

      assert.same({'production'}, dep.groups)
    end)

    it('dependency, hash and multipe groups', function()
      local dep = _M.parse_line('apicast scm-1|91a28825d759f580cae17c2344|foobar,production')
      assert.same({ hash = '91a28825d759f580cae17c2344' }, dep.source)
      assert.same({ 'foobar', 'production' }, dep.groups)
    end)

  end)

  describe(':resolve', function()
    local original_find

    before_each(function()
      original_find = rover_rockspec.find
    end)

    after_each(function()
      rover_rockspec.find = original_find
    end)

    local function fake_rockspec(name, version, subqueries)
      return {
        name = name,
        version = version or 'resolved',
        source = {},
        dependencies = { queries = subqueries or {} },
        rocks_provided = {},
      }
    end

    it('merges constraints from independent branches before resolving a shared dependency', function()
      -- app depends on both foo and bar, which each depend on "shared"
      -- under a different constraint (>= 1.1.1 and == 1.7.1 respectively).
      local shared_via_foo = queries.new('shared', nil, '1.1.1', false, nil, '>=')
      local shared_via_bar = queries.new('shared', nil, '1.7.1', false, nil, '==')

      local probe_specs = {
        app = fake_rockspec('app', nil, {
          queries.new('foo', nil, nil, false, nil, '>='),
          queries.new('bar', nil, nil, false, nil, '>='),
        }),
        foo = fake_rockspec('foo', nil, { shared_via_foo }),
        bar = fake_rockspec('bar', nil, { shared_via_bar }),
        shared = fake_rockspec('shared'),
      }

      local resolve_calls = {}

      rover_rockspec.find = function(query, no_cache)
        if no_cache ~= nil then
          -- probing call made while walking the graph
          return assert(probe_specs[query.name], 'unexpected rockspec lookup: ' .. query.name)
        end

        -- final resolution call, made once per collected package name
        resolve_calls[query.name] = query
        return fake_rockspec(query.name)
      end

      local roverfile = {
        modules = { { name = 'app', version = '>= 1.0', groups = { 'production' } } }
      }

      local lock = _M.new(roverfile)
      local dependencies = lock:resolve()

      assert.is_not_nil(dependencies.shared)

      -- both constraints on "shared" must have reached the final resolution
      -- query, instead of the first branch resolving it on its own.
      assert.equals(2, #resolve_calls.shared.constraints)

      local by_op = {}
      for _, constraint in ipairs(resolve_calls.shared.constraints) do
        by_op[constraint.op] = constraint.version.string
      end

      assert.equals('1.1.1', by_op['>='])
      assert.equals('1.7.1', by_op['=='])
    end)

    it('probes a package only once even when several branches depend on it', function()
      local probes = {}

      rover_rockspec.find = function(query, no_cache)
        if no_cache == nil then
          -- final resolution call
          return fake_rockspec(query.name)
        end

        probes[query.name] = (probes[query.name] or 0) + 1

        if query.name == 'app' then
          return fake_rockspec('app', nil, {
            queries.new('shared', nil, '1.0', false, nil, '>='),
            queries.new('shared', nil, '2.0', false, nil, '>='),
          })
        end

        return fake_rockspec(query.name)
      end

      local roverfile = {
        modules = { { name = 'app', version = '>= 1.0', groups = {} } }
      }

      local lock = _M.new(roverfile)
      lock:resolve()

      assert.equals(1, probes['shared'])
    end)

    it('errors out when no version satisfies the merged constraints', function()
      rover_rockspec.find = function(query, no_cache)
        if no_cache == nil then
          return nil, 'no version of ' .. query.name .. ' satisfies all constraints'
        end

        return fake_rockspec(query.name)
      end

      local roverfile = {
        modules = { { name = 'app', version = '>= 1.0', groups = {} } }
      }

      local lock = _M.new(roverfile)

      assert.has_error(function() lock:resolve() end)
    end)
  end)
end)
