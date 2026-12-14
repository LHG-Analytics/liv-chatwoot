require 'rails_helper'

# LIV: HMAC das chamadas do CRM (ts + "." + corpo), válido por 5 minutos.
RSpec.describe Crm::Assinatura do
  let(:corpo) { '{"a":1}' }

  def assinar(instante) = OpenSSL::HMAC.hexdigest('SHA256', 'segredo', "#{instante}.#{corpo}")

  def valida?(instante, assinatura = assinar(instante), segredo: 'segredo')
    described_class.valida?(segredo: segredo, timestamp: instante, assinatura: assinatura, corpo: corpo)
  end

  it 'aceita a assinatura certa, em segundos ou milissegundos' do
    expect(valida?(Time.now.to_i.to_s)).to be true
    expect(valida?((Time.now.to_f * 1000).to_i.to_s)).to be true
  end

  it 'recusa assinatura errada, vencida, sem segredo ou sem timestamp' do
    expect(valida?(Time.now.to_i.to_s, 'a' * 64)).to be false
    expect(valida?(6.minutes.ago.to_i.to_s)).to be false
    expect(valida?(Time.now.to_i.to_s, segredo: nil)).to be false
    expect(valida?('', assinar(''))).to be false
  end
end
