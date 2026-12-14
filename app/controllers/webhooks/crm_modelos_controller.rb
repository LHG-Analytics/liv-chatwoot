# LIV (A1): o CRM pede a criação na Meta de um modelo de WhatsApp escrito e aprovado lá.
# POST /webhooks/crm/modelos, assinado com CRM_CHAT_MODELOS_SECRET (Crm::Assinatura). Síncrono:
# - 201 { id_meta, status, categoria } quando cria; 200 com o mesmo formato se já existe (nome + idioma na WABA);
# - 422 { erro } para marca sem caixa, corpo incompleto ou recusa da Meta (com o texto dela);
# - 401 assinatura; 503 sem o segredo.
# A caixa (WABA e token) sai da marca (Crm::Caixas, env CRM_CAIXA_POR_MARCA); o CRM não vê token.
# Mesmo contrato do Chat LHG (crm-plano-modelos-numeros.md, A1).
class Webhooks::CrmModelosController < ActionController::API
  NOME = /\A[a-z0-9_]{1,512}\z/

  def create
    return head :service_unavailable if secret.blank?
    return head :unauthorized unless assinatura_valida?

    modelo = corpo
    erro = invalido(modelo)
    return render(json: { erro: erro }, status: :unprocessable_entity) if erro

    criar(modelo)
  end

  private

  def secret
    ENV.fetch('CRM_CHAT_MODELOS_SECRET', nil)
  end

  def assinatura_valida?
    Crm::Assinatura.valida?(segredo: secret, timestamp: request.headers['X-CRM-Timestamp'],
                            assinatura: request.headers['X-CRM-Assinatura'], corpo: request.raw_post)
  end

  def corpo
    parsed = JSON.parse(request.raw_post)
    parsed.is_a?(Hash) ? parsed : {}
  rescue JSON::ParserError
    {}
  end

  def invalido(modelo)
    return 'marca sem caixa no Chat Liv' unless Crm::Caixas.inbox(modelo['marca'])&.channel.is_a?(Channel::Whatsapp)
    return 'nome inválido (minúsculas, números e _)' unless modelo['nome'].to_s.match?(NOME)

    'idioma e corpo são obrigatórios' if modelo['idioma'].blank? || modelo['corpo'].blank?
  end

  def criar(modelo)
    channel = Crm::Caixas.inbox(modelo['marca']).channel
    situacao, dados = Crm::ModeloMetaService.new(channel: channel, modelo: modelo).perform
    Rails.logger.info "CRM modelo #{modelo['nome']} (#{modelo['marca']}): #{situacao} na Meta, #{dados[:status]}"
    render json: dados, status: situacao == :criado ? :created : :ok
  rescue Crm::ModeloMetaService::Erro => e
    Rails.logger.info "CRM modelo #{modelo['nome']} (#{modelo['marca']}): recusado (#{e.message})"
    render json: { erro: e.message }, status: :unprocessable_entity
  end
end
