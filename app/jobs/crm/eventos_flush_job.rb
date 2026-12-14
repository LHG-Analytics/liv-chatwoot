# LIV: manda ao CRM os eventos enfileirados por Crm::Eventos.push, em lotes de até 500 (contrato F3).
# Roda a cada minuto (config/schedule.yml) e também quando uma lista chega a 500.
# - 200: tira o lote da lista (o CRM devolve gravados/repetidos/recusados; no log, contagens e os motivos agrupados).
# - 4xx: não repete; descarta o lote e registra o motivo.
# - 5xx/timeout: mantém o lote e espera 1, 2, 4… até 30 min antes de tentar de novo.
class Crm::EventosFlushJob < ApplicationJob
  queue_as :campaign

  LOCK_KEY = 'liv:crm_eventos:flush_lock'.freeze
  FALHAS_KEY = 'liv:crm_eventos:falhas:%<tipo>s'.freeze
  PROXIMA_KEY = 'liv:crm_eventos:proxima:%<tipo>s'.freeze
  MAX_ESPERA = 30.minutes
  MAX_LOTES_POR_RODADA = 20

  def perform
    return unless Crm::Eventos.enabled?
    return unless Redis::Alfred.set(LOCK_KEY, 1, nx: true, ex: 5.minutes.to_i)

    begin
      Crm::Eventos::LISTS.each_key { |tipo| flush(tipo) }
    ensure
      Redis::Alfred.delete(LOCK_KEY)
    end
  end

  private

  def flush(tipo)
    MAX_LOTES_POR_RODADA.times do
      break if esperando?(tipo)

      lote = Redis::Alfred.lrange(Crm::Eventos::LISTS[tipo], 0, Crm::Eventos::LOTE - 1)
      break if lote.empty?
      break unless enviar(tipo, lote)
    end
  end

  def enviar(tipo, lote)
    response = HTTParty.post("#{Crm::Eventos.base_url}#{Crm::Eventos::PATHS[tipo]}",
                             headers: { 'Authorization' => "Bearer #{Crm::Eventos.token}", 'Content-Type' => 'application/json' },
                             body: { eventos: lote.map { |e| JSON.parse(e) } }.to_json, timeout: 20)
    return falhou(tipo, "HTTP #{response.code}") if response.code >= 500

    remover(tipo, lote.size)
    registrar(tipo, lote.size, response)
    true
  rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNREFUSED, Errno::ECONNRESET, OpenSSL::SSL::SSLError => e
    falhou(tipo, e.class.name)
  end

  def registrar(tipo, quantidade, response)
    corpo = response.parsed_response.is_a?(Hash) ? response.parsed_response : {}
    return registrar_aceito(tipo, quantidade, corpo) if response.code == 200

    # Só o código e o motivo: o corpo do erro pode ecoar o lote (com telefone).
    Rails.logger.error "CRM eventos #{tipo}: lote de #{quantidade} recusado (HTTP #{response.code}, " \
                       "motivo: #{corpo['motivo'] || corpo['erro']}) e descartado"
  end

  # Motivos agrupados (só o texto do motivo e a contagem; nada de telefone ou hash).
  def registrar_aceito(tipo, quantidade, corpo)
    recusados = Array(corpo['recusados'])
    motivos = recusados.map { |r| r.is_a?(Hash) ? r['motivo'].to_s : '?' }.tally.map { |motivo, n| "#{n}x #{motivo}" }.join('; ')
    Rails.logger.info "CRM eventos #{tipo}: #{quantidade} enviados, #{corpo['gravados']} gravados, " \
                      "#{corpo['repetidos']} repetidos, #{recusados.size} recusados#{" (#{motivos})" if recusados.any?}"
  end

  def remover(tipo, quantidade)
    Redis::Alfred.with { |conn| conn.ltrim(Crm::Eventos::LISTS[tipo], quantidade, -1) }
    Redis::Alfred.delete(format(FALHAS_KEY, tipo: tipo))
  end

  def falhou(tipo, motivo)
    falhas = Redis::Alfred.incr(format(FALHAS_KEY, tipo: tipo))
    espera = [(2**(falhas - 1)).minutes, MAX_ESPERA].min
    Redis::Alfred.set(format(PROXIMA_KEY, tipo: tipo), espera.from_now.to_i, ex: MAX_ESPERA.to_i)
    Rails.logger.warn "CRM eventos #{tipo}: falha #{falhas} (#{motivo}); nova tentativa em #{espera.inspect}"
    false
  end

  def esperando?(tipo)
    Redis::Alfred.get(format(PROXIMA_KEY, tipo: tipo)).to_i > Time.now.to_i
  end
end
