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
end
