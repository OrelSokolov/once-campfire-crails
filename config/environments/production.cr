# Loaded when CRails.env == "production"
if CRails.env.production?
  CRails.application.configure do |config|
    # HTTP_PORT comes from the bench harness (compare.rb config).
    if (port = ENV["HTTP_PORT"]?)
      config.port = port.to_i
    end

    # Rails-парити: production-сервер биндится на все интерфейсы (puma в
    # docker-образе Rails слушает 0.0.0.0). Дефолт фреймворка «localhost»
    # на musl/alpine резолвится только в ::1, и харнесс, ходящий на
    # 127.0.0.1, до сервера не достучится (compare.rb «failed to start»).
    config.host = "0.0.0.0"

    # production.rb:84-85 оракула: assume_ssl/force_ssl (HSTS + редирект
    # на https), пока не задан DISABLE_SSL — harness-прогоны и локальный
    # запуск идут по plain http за прокси без TLS.
    if ENV["DISABLE_SSL"]?.to_s.empty?
      config.assume_ssl = true
      config.force_ssl = true
    end
  end
end
