<?php

/**
 * Comunic - override do model User (Clientes > Usuarios).
 *
 * Carregado pelo mecanismo oficial de overrides do MagnusBilling
 * (BaseController::getOverrideModel + protected/config/overrides.php) SOMENTE nas
 * requisicoes do modulo "user". O arquivo oficial protected/models/User.php fica
 * intacto e a atualizacao oficial nao sobrescreve esta pasta.
 *
 * Campos novos (criados pelo PlanConsumptionSetup):
 *   plan_type        unlimited | franchise | minutes | consumption | NULL
 *   recurring_value  valor da recarga mensal (>= 0)
 *
 * Plano de Consumo (consumption): o valor recorrente e sempre 0 (gravado assim mesmo que
 * venha outro valor). O cliente consome em saldo negativo, entao precisa ser Pos-pago com
 * limite de credito > 0; no dia da rotina a recarga devolve o saldo a zero.
 *
 * Somente o administrador ve e altera esses campos. Para cliente e revenda (agente)
 * eles nao aparecem na leitura e nao sao gravados (o banco mantem o valor atual).
 */
class UserOR extends User
{
    public static $planTypes = ['unlimited', 'franchise', 'minutes', 'consumption'];

    public static function model($className = __CLASS__)
    {
        return parent::model($className);
    }

    public function rules()
    {
        $rules   = parent::rules();
        $rules[] = ['recurring_value', 'numerical', 'min' => 0, 'max' => 999999999];
        $rules[] = ['plan_type', 'in', 'range' => array_merge([''], self::$planTypes), 'allowEmpty' => true];
        $rules[] = ['plan_type', 'checkConsumptionPlan'];
        return $rules;
    }

    /** Plano de Consumo so funciona se o saldo puder ficar negativo: Pos-pago com limite de credito. */
    public function checkConsumptionPlan($attribute)
    {
        if ($this->plan_type !== 'consumption' || ! self::isAdminSession()) {
            return;
        }
        if ((int) $this->typepaid !== 1 || (float) $this->creditlimit <= 0) {
            $this->addError($attribute, Yii::t('zii', 'Consumption plan requires Post-paid and a credit limit greater than zero'));
        }
    }

    /**
     * Esconde os campos de plano de quem nao e administrador. Vale para a leitura
     * (lista/formulario) e para a gravacao (insert/update usam getAttributes), entao
     * cliente e revenda nao conseguem alterar o plano nem o valor recorrente.
     */
    public function getAttributes($names = true)
    {
        $attributes = parent::getAttributes($names);
        if (! self::isAdminSession()) {
            unset($attributes['plan_type'], $attributes['recurring_value']);
        }
        return $attributes;
    }

    public function beforeSave()
    {
        if (self::isAdminSession()) {
            $this->recurring_value = ($this->recurring_value === '' || $this->recurring_value === null)
                ? 0 : $this->recurring_value;
            $this->plan_type = ($this->plan_type === '' || $this->plan_type === null) ? null : $this->plan_type;
            if ($this->plan_type === 'consumption') {
                $this->recurring_value = 0; // consumo: a recarga so zera o saldo negativo
            }
        }
        return parent::beforeSave();
    }

    public static function isAdminSession()
    {
        return Yii::app() instanceof CWebApplication
            && ! empty(Yii::app()->session['isAdmin']);
    }
}
