require 'rails_helper'

# LIV (A1): o CRM pede a criação de um modelo de WhatsApp na Meta. A Meta é sempre simulada (WebMock).
RSpec.describe 'Webhooks::CrmModelosController', type: :request do
  let(:segredo) { 'segredo-de-teste' }
  let(:channel) do
    # A factory fixa api_key test_key e business_account_id (WABA) 123456789 nas caixas whatsapp_cloud.
    create(:channel_whatsapp, provider: 'whatsapp_cloud', validate_provider_config: false, sync_templates: false)
  end
  let(:graph) { 'https://graph.facebook.com/v22.0' }
  let(:arte_url) { 'https://crm.lhgmoteis.com.br/m/abc123.png' }
  let(:modelo) do
    { modelo_crm: '8', versao: 1, marca: 'liv', nome: 'liv_refuerzo_d3', idioma: 'es', categoria: 'MARKETING',
      corpo: 'Hola {{1}}, diciembre en Liv', exemplos: ['Ana'], rodape: nil,
      cabecalho: { tipo: 'image', exemplo_url: arte_url },
      botoes: [{ tipo: 'resposta_rapida', texto: 'No recibir promociones' },
               { tipo: 'url', texto: 'Reservar', url: 'https://crm.lhgmoteis.com.br/r/{{1}}',
                 exemplo: 'https://crm.lhgmoteis.com.br/r/a1b2c3-0123456789abcdef' }] }
  end
  let!(:busca) do
    stub_request(:get, %r{#{graph}/123456789/message_templates}).to_return(status: 200, body: { data: [] }.to_json, headers: json)
  end

  def json = { 'Content-Type' => 'application/json' }

  def pedir(corpo, timestamp: Time.now.to_i.to_s, assinatura: nil)
    raw = corpo.to_json
    assinatura ||= OpenSSL::HMAC.hexdigest('SHA256', segredo, "#{timestamp}.#{raw}")
    post '/webhooks/crm/modelos', params: raw,
                                  headers: { 'CONTENT_TYPE' => 'application/json', 'X-CRM-Timestamp' => timestamp, 'X-CRM-Assinatura' => assinatura }
  end

  def stub_upload
    stub_request(:get, arte_url).to_return(status: 200, body: 'PNGBYTES', headers: { 'Content-Type' => 'image/png' })
    stub_request(:get, "#{graph}/app?fields=id").with(headers: { 'Authorization' => 'Bearer test_key' })
                                                .to_return(status: 200, body: { id: 'app9' }.to_json, headers: json)
    stub_request(:post, %r{#{graph}/app9/uploads}).to_return(status: 200, body: { id: 'upload:sessao1' }.to_json, headers: json)
    upload = { headers: { 'Authorization' => 'OAuth test_key', 'file_offset' => '0' }, body: 'PNGBYTES' }
    stub_request(:post, "#{graph}/upload:sessao1").with(upload)
                                                  .to_return(status: 200, body: { h: 'HANDLE1' }.to_json, headers: json)
  end

  around { |example| with_modified_env(CRM_CHAT_MODELOS_SECRET: segredo) { example.run } }

  before { allow(Crm::Caixas).to receive(:por_marca).and_return({ 'liv' => channel.inbox.id }) }

  it 'cria na WABA da marca: imagem pelo header_handle, corpo com exemplo, botão de URL no índice 0; 201' do
    stub_upload
    criar = stub_request(:post, "#{graph}/123456789/message_templates")
            .to_return(status: 200, body: { id: '1717', status: 'PENDING', category: 'MARKETING' }.to_json, headers: json)

    pedir(modelo)

    expect(response).to have_http_status(:created)
    expect(response.parsed_body).to eq('id_meta' => '1717', 'status' => 'PENDING', 'categoria' => 'MARKETING')
    expect(criar.with do |req|
      b = JSON.parse(req.body)
      b['name'] == 'liv_refuerzo_d3' && b['language'] == 'es' && b['category'] == 'MARKETING' &&
        b['components'] == [
          { 'type' => 'HEADER', 'format' => 'IMAGE', 'example' => { 'header_handle' => ['HANDLE1'] } },
          { 'type' => 'BODY', 'text' => 'Hola {{1}}, diciembre en Liv', 'example' => { 'body_text' => [['Ana']] } },
          { 'type' => 'BUTTONS', 'buttons' => [
            { 'type' => 'URL', 'text' => 'Reservar', 'url' => 'https://crm.lhgmoteis.com.br/r/{{1}}',
              'example' => ['https://crm.lhgmoteis.com.br/r/a1b2c3-0123456789abcdef'] },
            { 'type' => 'QUICK_REPLY', 'text' => 'No recibir promociones' }
          ] }
        ]
    end).to have_been_made
  end

  it 'já existe na Meta (nome + idioma): 200 com o id e o status, sem recriar' do
    remove_request_stub(busca)
    stub_request(:get, %r{#{graph}/123456789/message_templates})
      .to_return(status: 200, headers: json,
                 body: { data: [{ id: '1717', name: 'liv_refuerzo_d3', language: 'es', status: 'APPROVED', category: 'MARKETING' }] }.to_json)

    pedir(modelo)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq('id_meta' => '1717', 'status' => 'APPROVED', 'categoria' => 'MARKETING')
    expect(a_request(:post, "#{graph}/123456789/message_templates")).not_to have_been_made
    expect(a_request(:get, arte_url)).not_to have_been_made
  end

  it 'recusa da Meta: 422 com o texto da Meta' do
    stub_upload
    stub_request(:post, "#{graph}/123456789/message_templates")
      .to_return(status: 400, headers: json, body: { error: { code: 100, message: 'Invalid parameter',
                                                              error_user_msg: 'Texto do botão inválido' } }.to_json)

    pedir(modelo)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body['erro']).to eq('100: Texto do botão inválido')
  end

  it 'criação estoura o tempo mas a Meta criou: confere de novo e devolve 201 com o id (sem 500)' do
    remove_request_stub(busca)
    achado = { data: [{ id: '1488', name: 'liv_refuerzo_d3', language: 'es', status: 'APPROVED', category: 'MARKETING' }] }
    stub_request(:get, %r{#{graph}/123456789/message_templates})
      .to_return(status: 200, body: { data: [] }.to_json, headers: json).then
      .to_return(status: 200, body: achado.to_json, headers: json)
    stub_request(:post, "#{graph}/123456789/message_templates").to_timeout

    pedir(modelo.merge(cabecalho: nil))

    expect(response).to have_http_status(:created)
    expect(response.parsed_body).to eq('id_meta' => '1488', 'status' => 'APPROVED', 'categoria' => 'MARKETING')
  end

  it 'criação estoura o tempo e o modelo não aparece: 422 tempo esgotado (o CRM pode reenviar)' do
    stub_request(:post, "#{graph}/123456789/message_templates").to_timeout

    pedir(modelo.merge(cabecalho: nil))

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body['erro']).to include('tempo esgotado')
  end

  it 'arte que não é JPG nem PNG: 422 sem chamar a criação' do
    stub_request(:get, arte_url).to_return(status: 200, body: 'GIF', headers: { 'Content-Type' => 'image/gif' })

    pedir(modelo)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body['erro']).to include('JPG ou PNG')
    expect(a_request(:post, "#{graph}/123456789/message_templates")).not_to have_been_made
  end

  it 'sem cabeçalho: não sobe arte' do
    criar = stub_request(:post, "#{graph}/123456789/message_templates")
            .to_return(status: 200, body: { id: '1718', status: 'PENDING', category: 'MARKETING' }.to_json, headers: json)

    pedir(modelo.merge(cabecalho: nil))

    expect(response).to have_http_status(:created)
    expect(criar.with { |req| JSON.parse(req.body)['components'].pluck('type') == %w[BODY BUTTONS] }).to have_been_made
    expect(a_request(:get, arte_url)).not_to have_been_made
  end

  it 'marca sem caixa ou nome inválido: 422 sem chamar a Meta' do
    pedir(modelo.merge(marca: 'lush'))
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body['erro']).to eq('marca sem caixa no Chat Liv')

    pedir(modelo.merge(nome: 'Liv Refuerzo'))
    expect(response).to have_http_status(:unprocessable_entity)
    expect(busca).not_to have_been_requested
  end

  it 'assinatura errada: 401; sem segredo: 503' do
    pedir(modelo, assinatura: 'a' * 64)
    expect(response).to have_http_status(:unauthorized)

    with_modified_env(CRM_CHAT_MODELOS_SECRET: nil) { pedir(modelo) }
    expect(response).to have_http_status(:service_unavailable)
    expect(busca).not_to have_been_requested
  end
end
