# frozen_string_literal: true

# ————— verify / benchmark / run —————

def run_henchmark(apps, extra)
  server, client = cpu_sets
  step "CPU: server=#{server} client=#{client}"
  args = ["--apps", apps.join(","), "--cpus", server, "--client-cpus", client,
          "--rounds", ENV.fetch("BENCH_ROUNDS", "3"),
          "--duration", ENV.fetch("BENCH_DURATION", "8")]
  # Route filter for apps that cannot serve the full contract set — the harness
  # still validates every route it measures.
  args.concat(["--routes", ENV["BENCH_ROUTES"]]) if ENV["BENCH_ROUTES"]
  sh!(File.join(HARNESS, "bin", "benchmark"), *args, *extra, env: harness_env)
end

def save_results(label)
  return if dry_run?
  results = File.join(HARNESS, "tmp", "bench", "results")
  latest = Dir[File.join(results, "*")].select { |d| File.directory?(d) }.max_by { |d| File.mtime(d) }
  return puts "(no results to copy)" unless latest
  dest = File.join(RESULTS_DIR, "#{Time.now.utc.strftime('%Y%m%d-%H%M%S')}-#{label}")
  FileUtils.mkdir_p(RESULTS_DIR)
  FileUtils.cp_r(latest, dest)
  step "Results: #{dest}"
end

desc "Preflight verification of images: contracts without load (verify[c] — selectively)"
task :verify, [:app] do |_t, args|
  abort "Docker daemon is not running — start Docker.app first" unless docker_ready?
  apps = each_app(args[:app])
  apps.each { |a| abort "Image #{IMAGE[a]} not built: rake build[#{a}]" unless image_exists?(IMAGE[a]) }
  Rake::Task["harness"].invoke # idempotent: fetches/checks the harness before the run
  if darwin?
    # The official flow needs taskset//proc and host-reachable --network host:
    # on a Mac the whole harness runs inside the Docker Desktop VM.
    run_harness_in_vm(apps, ["--preflight"])
  else
    run_henchmark(apps, ["--preflight"])
  end
end

desc "Formal benchmark (benchmark[c] — a single app; BENCH_APPS=crails,rust — several in one interleaved run). " \
     "On macOS the official docker flow runs inside the Docker Desktop VM."
task :benchmark, [:app] do |_t, args|
  apps = each_app(args[:app].to_s.empty? ? ENV["BENCH_APPS"] : args[:app])
  abort "Docker daemon is not running — start Docker.app first" unless docker_ready?
  apps.each { |a| abort "Image #{IMAGE[a]} not built: rake build[#{a}]" unless image_exists?(IMAGE[a]) }
  Rake::Task["harness"].invoke # idempotent: fetches/checks the harness before the run
  if darwin?
    # The official flow needs taskset//proc and host-reachable --network host:
    # on a Mac the whole harness runs inside the Docker Desktop VM.
    run_harness_in_vm(apps, [])
  else
    run_henchmark(apps, [])
  end
  save_results(apps.join("_"))
end

desc "Full cycle: deps → download → build (crails last) → harness → verify → benchmark"
task :run do
  %w[deps download build harness verify benchmark].each { |t| Rake::Task[t].invoke }
end

# Sequential full pass: a separate benchmark run per app (the runs are not
# parallelizable — one fixed port 25130 and one app container name per harness
# process, see ensure_vm_redis!/run_harness_in_vm). A failed app does not stop
# the queue; the closing report covers whatever completed.
desc "Benchmark every app one by one (failures skipped), then rake report"
task "benchmark:all" do
  abort "Docker daemon is not running — start Docker.app first" unless docker_ready?
  failed = []
  APP_ORDER.each do |app|
    unless image_exists?(IMAGE.fetch(app))
      step "benchmark:all: skip #{app} — image #{IMAGE[app]} not built (rake build[#{app}])"
      next
    end
    begin
      Rake::Task["benchmark"].reenable
      Rake::Task["benchmark"].invoke(app)
    rescue SystemExit, StandardError => e
      failed << app
      puts "benchmark:all: #{app} failed (#{e.class}: #{e.message.to_s.lines.first&.strip}) — continuing with the next app"
    end
  end
  Rake::Task["report"].invoke
  puts "benchmark:all: finished with failures: #{failed.join(", ")}" unless failed.empty?
  puts "benchmark:all: done (#{APP_ORDER.join(" → ")})"
end

task default: :run
