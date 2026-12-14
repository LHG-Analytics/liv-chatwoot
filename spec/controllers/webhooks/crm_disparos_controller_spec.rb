require 'rails_helper'

# LIV (5a): aviso assinado do CRM de lote de disparo de WhatsApp.
RSpec.describe 'Webhooks::CrmDisparosController', type: :request do
  let(:segredo) { 'segredo-de-teste' }
  let(:aviso) { { disparo_id: '123', canal: 'whatsapp', marca: 'liv', lote: 1, de: 8 } }

  def avisar(corpo, timestamp: Time.now.to_i.to_s, assinatura: nil)
    raw = corpo.to_json
    assinatura ||= OpenSSL::HMAC.hexdigest('SHA256', segredo, "#{timestamp}.#{raw}")
    post '/webhooks/crm/disparos', params: raw,
                                   headers: { 'CONTENT_TYPE' => 'application/json', 'X-CRM-Timestamp' => timestamp, 'X-CRM-Assinatura' => assinatura }
  end

  around { |example| with_modified_env(CRM_EXECUTOR_SECRET_WHATSAPP: segredo, CRM_CAIXA_POR_MARCA: '{"liv": 1}') { example.run } }

  it 'assinatura válida: 202 e enfileira o lote na fila campaign' do
    expect { avisar(aviso) }.to have_enqueued_job(Crm::DisparoLoteJob).with('123', 1).on_queue('campaign')
    expect(response).to have_http_status(:accepted)
  end

  it 'aceita o timestamp em milissegundos' do
    avisar(aviso, timestamp: (Time.now.to_f * 1000).to_i.to_s)
    expect(response).to have_http_status(:accepted)
  end

  it 'assinatura errada: 401 e nada enfileirado' do
    expect { avisar(aviso, assinatura: 'a' * 64) }.not_to have_enqueued_job(Crm::DisparoLoteJob)
    expect(response).to have_http_status(:unauthorized)
  end

  it 'assinatura vencida (mais de 5 min): 401' do
    avisar(aviso, timestamp: 6.minutes.ago.to_i.to_s)
    expect(response).to have_http_status(:unauthorized)
  end

  it 'marca fora de CRM_CAIXA_POR_MARCA ou canal e-mail: 422' do
    avisar(aviso.merge(marca: 'lush'))
    expect(response).to have_http_status(:unprocessable_entity)
    avisar(aviso.merge(canal: 'email'))
    expect(response).to have_http_status(:unprocessable_entity)
  end

  context 'without CRM_EXECUTOR_SECRET_WHATSAPP' do
    let(:segredo) { nil }

    it 'desligado: 503' do
      post '/webhooks/crm/disparos', params: aviso.to_json, headers: { 'CONTENT_TYPE' => 'application/json' }
      expect(response).to have_http_status(:service_unavailable)
    end
  end
end
