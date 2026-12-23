require 'rails_helper'

# LIV (5a): corpo da chamada à Cloud API para 1 pessoa de um disparo do CRM.
RSpec.describe Crm::WhatsappTemplateSender do
  let(:channel) do
    create(:channel_whatsapp, provider: 'whatsapp_cloud', validate_provider_config: false, sync_templates: false)
  end
  let(:meta_url) { %r{graph\.facebook\.com/v13\.0/.+/messages} }
  let(:pessoa) { { 'id_crm' => 'aaaaaaaaaaaaaaaa', 'contato' => '+593990000001', 'primeiro_nome' => 'Ana' } }
  let(:whatsapp) { { 'modelo' => 'liv_oferta', 'idioma' => 'es', 'parametros_corpo' => ['primeiro_nome'], 'botao_codigo' => 'k3f9qa' } }

  def componentes
    corpo = nil
    stub_request(:post, meta_url).to_return do |req|
      corpo = JSON.parse(req.body)
      { status: 200, body: { messages: [{ id: 'wamid.1' }] }.to_json, headers: { 'Content-Type' => 'application/json' } }
    end
    expect(described_class.new(channel: channel, disparo_id: '77', whatsapp: whatsapp).call('593990000001', pessoa)).to eq(['wamid.1', nil])
    corpo['template']['components']
  end

  it 'com cabecalho de imagem: header com o link, junto do corpo e do botão <código>-<id_crm>' do
    whatsapp['cabecalho'] = { 'tipo' => 'image', 'url' => 'https://crm.lhgmoteis.com.br/m/liv.jpg' }

    expect(componentes).to eq([
                                { 'type' => 'header',
                                  'parameters' => [{ 'type' => 'image', 'image' => { 'link' => 'https://crm.lhgmoteis.com.br/m/liv.jpg' } }] },
                                { 'type' => 'body', 'parameters' => [{ 'type' => 'text', 'text' => 'Ana' }] },
                                { 'type' => 'button', 'sub_type' => 'url', 'index' => '0',
                                  'parameters' => [{ 'type' => 'text', 'text' => 'k3f9qa-aaaaaaaaaaaaaaaa' }] }
                              ])
  end

  it 'sem cabecalho: não manda header (modelos só texto seguem iguais)' do
    expect(componentes.pluck('type')).to eq(%w[body button])
  end

  it 'cabecalho de outro tipo ou sem url: não manda header' do
    whatsapp['cabecalho'] = { 'tipo' => 'image', 'url' => '' }
    expect(described_class.new(channel: channel, disparo_id: '77', whatsapp: whatsapp).imagem).to be_nil
    whatsapp['cabecalho'] = { 'tipo' => 'video', 'url' => 'https://crm.lhgmoteis.com.br/v.mp4' }
    expect(described_class.new(channel: channel, disparo_id: '77', whatsapp: whatsapp).imagem).to be_nil
  end

  it 'corpo com campo da pessoa e texto fixo do público: {{1}} e {{2}} na ordem' do
    whatsapp['parametros_corpo'] = ['primeiro_nome', { 'texto' => 'viernes, 19h' }]

    expect(componentes.find { |c| c['type'] == 'body' }['parameters'])
      .to eq([{ 'type' => 'text', 'text' => 'Ana' }, { 'type' => 'text', 'text' => 'viernes, 19h' }])
  end

  it 'texto fixo vazio, acima de 60 caracteres ou com quebra de linha é inválido' do
    sender = lambda do |texto|
      described_class.new(channel: channel, disparo_id: '77', whatsapp: whatsapp.merge('parametros_corpo' => [{ 'texto' => texto }]))
    end

    expect(sender.call('viernes, 19h').textos_fixos_validos?).to be(true)
    expect(sender.call(' ').textos_fixos_validos?).to be(false)
    expect(sender.call('x' * 61).textos_fixos_validos?).to be(false)
    expect(sender.call("linea 1\nlinea 2").textos_fixos_validos?).to be(false)
  end

  it 'botao_valor: o parâmetro do botão é o valor fixo, igual para todos' do
    whatsapp.merge!('botao_codigo' => nil, 'botao_valor' => 'promo-diciembre')

    expect(componentes.find { |c| c['type'] == 'button' }['parameters']).to eq([{ 'type' => 'text', 'text' => 'promo-diciembre' }])
  end

  it 'sem botao_codigo e sem botao_valor: nenhum parâmetro de botão' do
    whatsapp.merge!('botao_codigo' => nil, 'botao_valor' => nil)

    expect(componentes.pluck('type')).to eq(%w[body])
  end

  describe 'desfecho incerto (terceiro elemento)' do
    def enviar = described_class.new(channel: channel, disparo_id: '77', whatsapp: whatsapp).call('593990000001', pessoa)

    def responder(status, body)
      stub_request(:post, meta_url).to_return(status: status, body: body.to_json, headers: { 'Content-Type' => 'application/json' })
    end

    it 'sem resposta depois de sair daqui: incerto' do
      [Net::ReadTimeout, Errno::ECONNRESET, OpenSSL::SSL::SSLError].each do |erro|
        stub_request(:post, meta_url).to_raise(erro)
        expect(enviar).to eq([nil, "rede: #{erro.name}", true])
      end
    end

    it 'não chegou a sair: falha simples' do
      [Net::OpenTimeout, SocketError, Errno::ECONNREFUSED].each do |erro|
        stub_request(:post, meta_url).to_raise(erro)
        expect(enviar).to eq([nil, "rede: #{erro.name}"])
      end
    end

    it '200 sem wamid e 5xx sem código da Meta: incerto' do
      responder(200, {})
      expect(enviar).to eq([nil, '200: erro da Meta', true])
      responder(503, {})
      expect(enviar).to eq([nil, '503: erro da Meta', true])
    end

    it 'erro com código da Meta, mesmo 5xx: falha simples' do
      responder(500, { error: { code: 131_000, message: 'Something went wrong' } })
      expect(enviar).to eq([nil, '131000: Something went wrong'])
    end
  end
end
