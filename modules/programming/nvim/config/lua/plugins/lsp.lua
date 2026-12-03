local pending_typescript_checks = {}

local function project_tsc(root)
  return vim.fs.joinpath(root, "node_modules", ".bin", "tsc")
end

local function check_native_typescript(compiler, on_result)
  if vim.fn.executable(compiler) ~= 1 then
    return on_result(false)
  end

  local callbacks = pending_typescript_checks[compiler]
  if callbacks then
    table.insert(callbacks, on_result)
    return
  end
  callbacks = { on_result }
  pending_typescript_checks[compiler] = callbacks

  local function finish(result)
    pending_typescript_checks[compiler] = nil
    local version = result and result.code == 0 and vim.version.parse(result.stdout or "")
    local native = version and version.major >= 7 or false
    for _, callback in ipairs(callbacks) do
      callback(native)
    end
  end

  local started = pcall(
    vim.system,
    { compiler, "--version" },
    { text = true, timeout = 2500 },
    vim.schedule_wrap(finish)
  )
  if not started then
    finish()
  end
end

local function typescript_root_dir(use_native)
  return function(bufnr, on_dir)
    local manifest_root = vim.fs.root(bufnr, "package.json")
    local package_root = vim.fs.root(bufnr, { { "tsconfig.json", "jsconfig.json", "package.json", ".git" } })
    local workspace_root = vim.fs.root(
      bufnr,
      { "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "bun.lockb", "bun.lock", ".git" }
    ) or package_root
    if not workspace_root then
      return
    end

    local compiler_root = package_root or workspace_root
    for _, root in ipairs({ manifest_root or compiler_root, compiler_root, workspace_root }) do
      if vim.fn.executable(project_tsc(root)) == 1 then
        compiler_root = root
        break
      end
    end

    local filename = vim.api.nvim_buf_get_name(bufnr)
    check_native_typescript(project_tsc(compiler_root), function(native)
      if native ~= use_native or not vim.api.nvim_buf_is_valid(bufnr) then
        return
      end
      if vim.api.nvim_buf_get_name(bufnr) ~= filename then
        return
      end

      vim.b[bufnr].typescript_server = native and "tsc" or "ts_ls"
      on_dir(native and compiler_root or manifest_root or package_root or workspace_root)
    end)
  end
end

local function is_typescript_import_action(action, server_name)
  if server_name == "ts_ls" then
    local command = action.command
    return type(command) == "table"
      and command.command == "_typescript.applyCodeActionCommand"
      and vim.tbl_get(command, "arguments", 1, "action", "fixName") == "import"
  end

  -- The native server returns generic quickfixes without a fix ID.
  local title = action.title
  return vim.startswith(title, "Add import from ")
    or vim.startswith(title, "Update import from ")
    or title:match([=[^Import ['"].+['"] from ['"]]=]) ~= nil
end

local function on_lsp_attach(event)
  local client = vim.lsp.get_client_by_id(event.data.client_id)
  if not client then
    return
  end
  local bufnr = event.buf
  local is_typescript = client.name == "tsc" or client.name == "ts_ls"

  if is_typescript then
    local selected_server = vim.b[bufnr].typescript_server
    if selected_server and client.name ~= selected_server then
      -- LspAttach fires before Neovim records this client as attached.
      vim.schedule(function()
        if
          vim.api.nvim_buf_is_valid(bufnr)
          and vim.b[bufnr].typescript_server ~= client.name
          and vim.lsp.buf_is_attached(bufnr, client.id)
        then
          vim.lsp.buf_detach_client(bufnr, client.id)
        end
      end)
      return
    end

    local previous_server = client.name == "tsc" and "ts_ls" or "tsc"
    for _, previous in ipairs(vim.lsp.get_clients({ bufnr = bufnr, name = previous_server })) do
      vim.lsp.buf_detach_client(bufnr, previous.id)
    end
  end

  local function map_lsp_key(keys, action, description)
    vim.keymap.set("n", keys, action, { buffer = bufnr, desc = "LSP: " .. description })
  end

  vim.keymap.set("n", "<leader>cr", function()
    return ":IncRename " .. vim.fn.expand("<cword>")
  end, { buffer = bufnr, expr = true, desc = "LSP: Rename" })

  map_lsp_key("<leader>ca", function()
    local ok, preview = pcall(require, "actions-preview")
    if ok then
      preview.code_action()
    else
      vim.lsp.buf.code_action()
    end
  end, "Code Actions")
  map_lsp_key("<leader>gr", Snacks.picker.lsp_references, "Goto References")
  map_lsp_key("<leader>gi", Snacks.picker.lsp_implementations, "Goto Implementation")
  map_lsp_key("<leader>gd", Snacks.picker.lsp_definitions, "Goto Definition")
  map_lsp_key("<leader>gD", Snacks.picker.lsp_declarations, "Goto Declaration")
  map_lsp_key("<leader>gy", Snacks.picker.lsp_type_definitions, "Goto Type Definition")
  map_lsp_key("<leader>lw", Snacks.picker.lsp_symbols, "Document Symbols")
  map_lsp_key("<leader>lW", Snacks.picker.lsp_workspace_symbols, "Workspace Symbols")
  map_lsp_key("<leader>ll", Snacks.picker.lsp_workspace_symbols, "Live Workspace Symbols")
  map_lsp_key("<leader>li", Snacks.picker.lsp_incoming_calls, "Incoming Calls")
  map_lsp_key("<leader>lo", Snacks.picker.lsp_outgoing_calls, "Outgoing Calls")
  map_lsp_key("<leader>lf", Snacks.picker.lsp_symbols, "LSP Finder")
  map_lsp_key("<leader>ld", Snacks.picker.diagnostics_buffer, "Document Diagnostics")
  map_lsp_key("<leader>lD", Snacks.picker.diagnostics, "Workspace Diagnostics")

  if client:supports_method(vim.lsp.protocol.Methods.textDocument_inlayHint, bufnr) then
    map_lsp_key("<leader>uh", function()
      vim.lsp.inlay_hint.enable(not vim.lsp.inlay_hint.is_enabled({ bufnr = bufnr }), { bufnr = bufnr })
    end, "Toggle Inlay Hints")

    if is_typescript then
      vim.lsp.inlay_hint.enable(true, { bufnr = bufnr })
    end
  end

  if client.name == "ruff" then
    client.server_capabilities.hoverProvider = false
  end

  if is_typescript then
    map_lsp_key("<leader>Lwo", function()
      vim.lsp.buf.code_action({
        apply = true,
        context = { only = { "source.organizeImports" }, diagnostics = {} },
      })
    end, "Organize Imports")

    map_lsp_key("<leader>Lwa", function()
      vim.lsp.buf.code_action({
        apply = true,
        context = { only = { "quickfix" } },
        filter = function(action, client_id)
          return client.id == client_id and is_typescript_import_action(action, client.name)
        end,
      })
    end, "Add Missing Import")
  end

  if client.name == "eslint" then
    map_lsp_key("<leader>Lwe", "<cmd>LspEslintFixAll<cr>", "ESLint Fix All")
  end

  if client:supports_method(vim.lsp.protocol.Methods.textDocument_codeLens, bufnr) then
    map_lsp_key("<leader>lc", vim.lsp.codelens.run, "Run CodeLens")
  end
end

return {
  {
    "folke/lazydev.nvim",
    ft = "lua",
    opts = {
      library = {
        { path = "${3rd}/luv/library", words = { "vim%.uv" } },
      },
    },
  },
  {
    "neovim/nvim-lspconfig",
    dependencies = {
      { "j-hui/fidget.nvim", opts = {} },
      "saghen/blink.cmp",
    },
    config = function()
      local lsp_attach_group = vim.api.nvim_create_augroup("lsp-attach", { clear = true })

      vim.api.nvim_create_autocmd("LspAttach", {
        group = lsp_attach_group,
        callback = on_lsp_attach,
      })

      if vim.g.vscode then
        return
      end

      require("config.diagnostics")

      local capabilities = require("blink.cmp").get_lsp_capabilities()

      local servers = {
        harper_ls = {
          filetypes = {
            "c",
            "cpp",
            "javascript",
            "javascriptreact",
            "julia",
            "markdown",
            "python",
            "quarto",
            "rmd",
            "rust",
            "tex",
            "text",
            "typescript",
            "typescriptreact",
            "typst",
          },
          settings = {
            ["harper-ls"] = {
              diagnosticSeverity = "hint",
              dialect = "American",
              maxFileLength = 120000,
              userDictPath = vim.fn.expand("~/dotfiles/misc/harper/dictionary.txt"),
              workspaceDictPath = ".harper-dictionary.txt",
              excludePatterns = {
                "**/node_modules/**",
                "**/vendor/**",
                "**/dist/**",
                "**/build/**",
                "**/target/**",
                "**/.git/**",
                "**/*.lock",
                "**/CHANGELOG.*",
                "**/TODO.*",
                "**/.env*",
                "**/.gitignore",
              },
              linters = {
                SpellCheck = true,
                SpelledNumbers = false,
                AnA = true,
                SentenceCapitalization = true,
                UnclosedQuotes = true,
                WrongQuotes = false,
                LongSentences = true,
                RepeatedWords = true,
                Spaces = true,
                Matcher = true,
                CorrectNumberSuffix = true,
              },
            },
          },
        },
        clangd = {},
        biome = {},
        cssls = {},
        emmet_language_server = {
          filetypes = {
            "css",
            "eruby",
            "html",
            "javascript",
            "javascriptreact",
            "less",
            "sass",
            "scss",
            "svelte",
            "typescriptreact",
            "vue",
          },
        },
        eslint = {},
        html = {},
        jsonls = {},
        svelte = {},
        tailwindcss = {
          -- lspconfig falls back to `.git` for Tailwind 4, which starts the
          -- server in every repository. Only start it where Tailwind is used.
          root_dir = function(bufnr, on_dir)
            local root = vim.fs.root(bufnr, {
              "tailwind.config.js",
              "tailwind.config.cjs",
              "tailwind.config.mjs",
              "tailwind.config.ts",
              "postcss.config.js",
              "postcss.config.cjs",
              "postcss.config.mjs",
              "postcss.config.ts",
            })
            if not root then
              root = vim.fs.root(bufnr, { ".git" })
              local package_json = root and vim.fs.joinpath(root, "package.json")
              if not package_json or vim.uv.fs_stat(package_json) == nil then
                return
              end
              local contents = table.concat(vim.fn.readfile(package_json), "\n")
              if not contents:find("tailwindcss", 1, true) then
                return
              end
            end
            on_dir(root)
          end,
        },
        jetls = {},
        tsc = {
          -- ts-expand-hover.nvim uses this to expand hover types.
          capabilities = { experimental = { hoverVerbosityLevel = true } },
          root_dir = typescript_root_dir(true),
          cmd = function(dispatchers, config)
            return vim.lsp.rpc.start(
              { project_tsc(config.root_dir), "--lsp", "--stdio" },
              dispatchers,
              { cwd = config.root_dir }
            )
          end,
        },
        ts_ls = {
          root_dir = typescript_root_dir(false),
        },
        yamlls = {},
        astro = {
          filetypes = { "astro", "mdx" },
        },
        ruff = {
          init_options = {
            settings = {
              configurationPreference = "filesystemFirst",
            },
          },
        },
        ty = {
          settings = {
            ty = {
              diagnosticMode = "workspace",
              inlayHints = {
                variableTypes = true,
                callArgumentNames = true,
              },
              completions = {
                autoImport = true,
                completeFunctionParentheses = false,
              },
              configuration = {
                analysis = {
                  ["replace-imports-with-any"] = {
                    "astropy.**",
                    "astroquery.**",
                    "photutils.**",
                    "sunpy.**",
                    "gatspy.**",
                    "sep",
                    "reproject.**",
                    "specutils.**",
                    "regions",
                    "imutils",
                    "ccdproc.**",
                    "astrometry.**",
                    "emcee",
                    "corner",
                    "petrofit.**",
                    "lenstools.**",
                    "extinction",
                    "dustapprox.**",
                    "galpy.**",
                    "pynbody.**",
                    "yt.**",
                    "pyregion.**",
                    "aplpy.**",
                  },
                },
              },
            },
          },
        },
        marksman = {},
        nixd = {},
        tinymist = {
          root_markers = { "typst.toml", ".git" },
          settings = {
            exportPdf = "onType",
          },
        },
        lua_ls = {
          settings = {
            Lua = {
              completion = { callSnippet = "Replace" },
            },
          },
        },
      }

      for server_name, server_opts in pairs(servers) do
        server_opts.capabilities = vim.tbl_deep_extend("force", {}, capabilities, server_opts.capabilities or {})
        vim.lsp.config(server_name, server_opts)
        vim.lsp.enable(server_name)
      end
    end,
  },
}
