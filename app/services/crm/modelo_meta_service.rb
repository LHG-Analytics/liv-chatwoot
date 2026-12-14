# LIV (A1): cria na Meta um modelo de WhatsApp escrito e aprovado no CRM, na WABA da caixa da marca.
# - Idempotente por nome + idioma: se já existe na WABA, devolve o id e o status dele, sem recriar.
# - Cabeçalho IMAGE: baixa a arte pública do CRM e sobe pela Resumable Upload API (app do token da caixa,
#   descoberto por GET /app; WHATSAPP_APP_ID só como reserva) para ter o header_handle do exemplo.
# - Botões: URL dinâmica sempre no índice 0 (é o que o 5a manda), depois as respostas rápidas.
# Devolve [:criado | :existente, { id_meta, status, categoria }] ou levanta Erro com o texto da Meta.
class Crm::ModeloMetaService
  class Erro < StandardError; end

  ARTE_MAXIMA = 5.megabytes
  ARTE_TIPOS = %w[image/jpeg image/png].freeze
  TIMEOUT = 15

  pattr_initialize [:channel!, :modelo!]

  def perform
    existente = buscar_existente
    return [:existente, existente] if existente

    corpo = graph(:post, "#{waba}/message_templates", body: payload.to_json, headers: { 'Content-Type' => 'application/json' })
    [:criado, { id_meta: corpo['id'].to_s, status: corpo['status'], categoria: corpo['category'] }]
  end

  private

  def waba = channel.provider_config['business_account_id']
  def token = channel.provider_config['api_key']

  def buscar_existente
    corpo = graph(:get, "#{waba}/message_templates", query: { name: modelo['nome'], fields: 'id,name,language,status,category', limit: 50 })
    achado = Array(corpo['data']).find { |t| t['name'] == modelo['nome'] && t['language'] == modelo['idioma'] }
    achado && { id_meta: achado['id'].to_s, status: achado['status'], categoria: achado['category'] }
  end

  def payload
    { name: modelo['nome'], language: modelo['idioma'], category: modelo['categoria'].presence || 'MARKETING', components: componentes }
  end

  def componentes
    lista = []
    lista << { type: 'HEADER', format: 'IMAGE', example: { header_handle: [header_handle] } } if imagem?
    corpo = { type: 'BODY', text: modelo['corpo'] }
    corpo[:example] = { body_text: [Array(modelo['exemplos'])] } if Array(modelo['exemplos']).any?
    lista << corpo
    lista << { type: 'FOOTER', text: modelo['rodape'] } if modelo['rodape'].present?
    lista << { type: 'BUTTONS', buttons: botoes } if botoes.any?
    lista
  end

  def botoes
    @botoes ||= Array(modelo['botoes']).sort_by { |b| b['tipo'] == 'url' ? 0 : 1 }.map do |b|
      if b['tipo'] == 'url'
        { type: 'URL', text: b['texto'], url: b['url'], example: [b['exemplo']].compact }
      else
        { type: 'QUICK_REPLY', text: b['texto'] }
      end
    end
  end

  def imagem?
    modelo.dig('cabecalho', 'tipo') == 'image'
  end

  def header_handle
    arte = baixar_arte
    sessao = graph(:post, "#{app_id}/uploads", query: { file_name: File.basename(URI(arte_url).path), file_length: arte[:bytes].bytesize,
                                                        file_type: arte[:tipo] })
    resposta = HTTParty.post(Crm::Disparos.graph_url(sessao['id']), body: arte[:bytes], timeout: TIMEOUT,
                                                                    headers: { 'Authorization' => "OAuth #{token}", 'file_offset' => '0' })
    (resposta.parsed_response.is_a?(Hash) && resposta.parsed_response['h'].presence) || raise(Erro, "upload da arte: #{erro_meta(resposta)}")
  end

  def arte_url = modelo.dig('cabecalho', 'exemplo_url').to_s

  def baixar_arte
    raise Erro, 'cabeçalho de imagem sem exemplo_url https' unless arte_url.start_with?('https://')

    resposta = HTTParty.get(arte_url, timeout: TIMEOUT)
    tipo = resposta.headers['content-type'].to_s.split(';').first
    raise Erro, "arte indisponível (HTTP #{resposta.code})" unless resposta.success?
    raise Erro, "arte precisa ser JPG ou PNG (veio #{tipo})" unless ARTE_TIPOS.include?(tipo)
    raise Erro, 'arte acima de 5 MB' if resposta.body.bytesize > ARTE_MAXIMA

    { bytes: resposta.body, tipo: tipo }
  end

  # O upload precisa ser no app dono do token da caixa (há mais de um app Meta).
  def app_id
    @app_id ||= graph(:get, 'app', query: { fields: 'id' })['id'].presence || raise(Erro, 'sem app')
  rescue Erro
    GlobalConfigService.load('WHATSAPP_APP_ID', '').presence || raise(Erro, 'não foi possível descobrir o app Meta do token da caixa')
  end

  def graph(metodo, caminho, query: {}, body: nil, headers: {})
    resposta = HTTParty.send(metodo, Crm::Disparos.graph_url(caminho), query: query, body: body, timeout: TIMEOUT,
                                                                       headers: headers.merge('Authorization' => "Bearer #{token}"))
    raise Erro, erro_meta(resposta) unless resposta.success?

    resposta.parsed_response.is_a?(Hash) ? resposta.parsed_response : {}
  rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNREFUSED, Errno::ECONNRESET, OpenSSL::SSL::SSLError => e
    raise Erro, "rede: #{e.class.name}"
  end

  def erro_meta(resposta)
    erro = resposta.parsed_response.is_a?(Hash) ? (resposta.parsed_response['error'] || {}) : {}
    texto = erro['error_user_msg'].presence || erro['message'].presence || "HTTP #{resposta.code}"
    "#{erro['code'] || resposta.code}: #{texto}"[0, 300]
  end
end
