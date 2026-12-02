local julia_projects = require("config.julia-projects")

---@type vim.lsp.Config
return {
  cmd = function(dispatchers, client_config)
    local context = julia_projects.context(client_config.root_dir or vim.fn.getcwd())
    local jetls_project = vim.fs.joinpath(vim.env.HOME, ".julia/environments/apps/JETLS")
    local julia = julia_projects.executable()
    if julia == "" then
      error("JETLS requires Julia on Neovim's PATH or JETLS_JULIA_CMD/JULIA_APPS_JULIA_CMD")
    end
    if vim.fn.filereadable(vim.fs.joinpath(jetls_project, "Project.toml")) ~= 1 then
      error("JETLS Julia app environment is missing: " .. jetls_project)
    end

    local julia_load_path = vim.deepcopy(context.load_path)
    table.insert(julia_load_path, #julia_load_path, jetls_project)
    local cmd_env = vim.tbl_extend("force", client_config.cmd_env or {}, context.env, {
      JULIA_LOAD_PATH = table.concat(julia_load_path, ":"),
    })

    -- The JETLS CLI deliberately replaces LOAD_PATH while serving.
    -- Start its exported server loop directly so Julia keeps the
    -- ancestor projects in LOAD_PATH for per-file project activation.
    local jetls_launcher = [[
      using JETLS

      core = Base.require(JETLS, :JETLSCore)
      core.JETLS_VERSION[] = JETLS.JETLS_VERSION
      core.JETLS_MODULE[] = JETLS
      client_pid_index = findfirst(==("--clientProcessId"), ARGS)
      client_pid_index === nothing && error("JETLS requires --clientProcessId")
      client_pid = parse(Int, ARGS[client_pid_index + 1])
      exit(core.runserver(stdin, stdout; client_process_id=client_pid))
    ]]

    return vim.lsp.rpc.start(
      {
        julia,
        "--startup-file=no",
        "--history-file=no",
        "--threads=16",
        "-e",
        jetls_launcher,
        "--",
        "serve",
        "--stdio",
        "--clientProcessId",
        tostring(vim.fn.getpid()),
      },
      dispatchers,
      {
        cwd = context.workspace,
        env = cmd_env,
      }
    )
  end,
  filetypes = { "julia" },
  root_markers = julia_projects.root_markers,
  init_options = {
    reuse_native_inference = true,
  },
  settings = {
    jetls = {
      full_analysis = {
        debounce = 2.0,
        auto_instantiate = false,
      },
      diagnostic = {
        enabled = true,
        all_files = true,
        allow_unused_underscore = true,
      },
      code_lens = {
        references = true,
        testrunner = true,
      },
      inlay_hint = {
        block_end = { enabled = true, min_lines = 15 },
        types = { enabled = true },
      },
    },
  },
}
