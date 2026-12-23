# LIV (5a): envia 1 modelo de WhatsApp de um disparo do CRM pela Cloud API, com:
# - cabeçalho com imagem = link público de 'cabecalho' { tipo: 'image', url } (quando o lote traz);
# - corpo {{n}} = itens de 'parametros_corpo': nome de campo da pessoa ('primeiro_nome') ou texto fixo do
#   público { texto } (até 60 caracteres, sem quebra de linha);
# - botão de URL dinâmica {{1}} = '<botao_codigo>-<id_crm>' (botao_codigo) ou o valor fixo botao_valor;
#   sem os dois, nenhum parâmetro de botão (URL fixa ou sem botão de URL);
# - biz_opaque_callback_data = 'crm:<disparo_id>:<id_crm>'.
# Devolve [wamid, nil] ou [nil, motivo]. O motivo é o código e o título da Meta, sem contato.
# Com desfecho incerto (a mensagem pode ter saído) devolve [nil, motivo, true].
class Crm::WhatsappTemplateSender
  pattr_initialize [:channel!, :disparo_id!, :whatsapp!]

  def call(waid, pessoa)
    response = HTTParty.post(url, headers: headers, body: body(waid, pessoa).to_json, timeout: 20)
    corpo = response.parsed_response.is_a?(Hash) ? response.parsed_response : {}
    wamid = corpo.dig('messages', 0, 'id')
    return [wamid, nil] if response.success? && wamid.present?

    recusa(response, corpo['error'] || {})
  rescue Net::OpenTimeout, SocketError, Errno::ECONNREFUSED => e
    [nil, "rede: #{e.class.name}"]
  rescue Net::ReadTimeout, Errno::ECONNRESET, OpenSSL::SSL::SSLError => e
    [nil, "rede: #{e.class.name}", true]
  end

  TEXTO_FIXO_MAXIMO = 60

  def parametros_corpo(pessoa)
    Array(whatsapp['parametros_corpo']).map { |item| item.is_a?(Hash) ? item['texto'].to_s.strip : pessoa[item].to_s.strip }
  end

  def textos_fixos_validos?
    Array(whatsapp['parametros_corpo']).grep(Hash).all? do |item|
      texto = item['texto'].to_s
      texto.strip.present? && texto.length <= TEXTO_FIXO_MAXIMO && !texto.match?(/[\r\n]/)
    end
  end

  def imagem
    whatsapp.dig('cabecalho', 'url').presence if whatsapp.dig('cabecalho', 'tipo') == 'image'
  end

  private

  # 2xx sem wamid, ou 5xx sem o código da Meta, não diz se a mensagem saiu.
  def recusa(response, erro)
    falha = [nil, motivo_meta(erro, response.code)]
    response.success? || (response.code >= 500 && erro['code'].blank?) ? falha + [true] : falha
  end

  def motivo_meta(erro, http_code)
    texto = erro['message'].presence || erro['title'].presence || 'erro da Meta'
    "#{erro['code'] || http_code}: #{texto}"[0, 200]
  end

  def url
    "#{ENV.fetch('WHATSAPP_CLOUD_BASE_URL', 'https://graph.facebook.com')}/v13.0/#{channel.provider_config['phone_number_id']}/messages"
  end

  def headers
    { 'Authorization' => "Bearer #{channel.provider_config['api_key']}", 'Content-Type' => 'application/json' }
  end

  def body(waid, pessoa)
    {
      messaging_product: 'whatsapp', recipient_type: 'individual', to: waid, type: 'template',
      template: { name: whatsapp['modelo'], language: { policy: 'deterministic', code: whatsapp['idioma'] }, components: components(pessoa) },
      biz_opaque_callback_data: "crm:#{disparo_id}:#{pessoa['id_crm']}"
    }
  end

  def components(pessoa)
    lista = []
    lista << { type: 'header', parameters: [{ type: 'image', image: { link: imagem } }] } if imagem
    corpo = parametros_corpo(pessoa).map { |texto| { type: 'text', text: texto } }
    lista << { type: 'body', parameters: corpo } if corpo.any?
    botao = parametro_botao(pessoa)
    lista << { type: 'button', sub_type: 'url', index: '0', parameters: [{ type: 'text', text: botao }] } if botao
    lista
  end

  def parametro_botao(pessoa)
    return "#{whatsapp['botao_codigo']}-#{pessoa['id_crm']}" if whatsapp['botao_codigo'].present?

    whatsapp['botao_valor'].presence
  end
end
