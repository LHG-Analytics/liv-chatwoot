require 'rails_helper'

# LIV: mapa marca do CRM → caixa de WhatsApp, vindo da env CRM_CAIXA_POR_MARCA.
RSpec.describe Crm::Caixas do
  it 'lê o JSON da env e normaliza marca e id' do
    with_modified_env(CRM_CAIXA_POR_MARCA: '{"liv": "3", "teste": 7}') do
      expect(described_class.por_marca).to eq('liv' => 3, 'teste' => 7)
      expect(described_class.marca?('liv')).to be true
      expect(described_class.marca?('lush')).to be false
    end
  end

  it 'sem env, JSON inválido ou que não é objeto: nenhuma marca' do
    with_modified_env(CRM_CAIXA_POR_MARCA: nil) { expect(described_class.por_marca).to eq({}) }
    with_modified_env(CRM_CAIXA_POR_MARCA: '{liv') { expect(described_class.por_marca).to eq({}) }
    with_modified_env(CRM_CAIXA_POR_MARCA: '[1]') { expect(described_class.por_marca).to eq({}) }
  end

  it 'inbox devolve a caixa da marca' do
    inbox = create(:inbox)
    with_modified_env(CRM_CAIXA_POR_MARCA: { liv: inbox.id }.to_json) do
      expect(described_class.inbox('liv')).to eq(inbox)
      expect(described_class.inbox('lush')).to be_nil
    end
  end
end
