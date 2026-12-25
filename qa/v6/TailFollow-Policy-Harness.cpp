
#include <cassert>
#include <iostream>
#include <string>
#include <regex>
#include <vector>
#include <functional>
struct QString {
 std::string s;
 QString(const char* p=""):s(p){} QString(std::string v):s(v){}
 bool isEmpty()const{return s.empty();}
 bool contains(const std::regex &r)const{return std::regex_search(s,r);}
 template<class T> QString arg(const T&)const{return *this;}
 friend bool operator==(const QString&a,const QString&b){return a.s==b.s;}
 friend bool operator!=(const QString&a,const QString&b){return !(a==b);}
};
namespace Radio { bool is_callsign(const QString&v){return !v.s.empty() && v.s!="INVALID";} }
enum class SpecOp {NONE,FOX,HOUND,CONTEST};
enum {CALLING,REPLYING,REPORT,ROGER_REPORT,ROGERS,SIGNOFF};
struct Check{bool checked;bool isChecked() const{return checked;}};
struct Spin {int val,min=200,max=3000;int changes=0;int value()const{return val;}int minimum()const{return min;}int maximum()const{return max;}void setValue(int v){val=v;changes++;}};
struct Entry{QString val;QString text()const{return val;}};
struct Words{QString payload;QString value(int)const{return payload;}};
struct Message{bool standard=true,tx=false,low=false;bool isStandardMessage()const{return standard;}bool isTX()const{return tx;}bool isLowConfidence()const{return low;}};
struct Scenario {
 bool enabled=true,autoCall=true,autoCQ=false,pounce=false,hold=false,transmitting=false,txReady=false,tune=false,disk=false,doubleClick=false,selected=false,senderMe=true,terminal=false;
 bool accept=true,wrongDx=false,wrongRx=false,holdAfter=false,transmittingAfter=false;
 QString mode="FT8",last="K1AAA",caller="K2BBB",me="K3CCC",selectedBase="",target="K2BBB",payload="EM74";
 int progress=CALLING,after=REPORT,df=1780,previousTx=780;
 SpecOp spec=SpecOp::NONE;
 Message msg;
};
struct Result{int tx,changes,processCalls;};
Result run(Scenario s) {
 auto m_mode=s.mode; auto m_specOp=s.spec; auto m_QSOProgress=s.progress;
 bool m_transmitting=s.transmitting,m_tx_when_ready=s.txReady,m_tune=s.tune,m_diskData=s.disk,m_bDoubleClicked=s.doubleClick;
 auto m_lastCall=s.last,m_baseCall=s.me,hiscall=s.caller,selected_dx_base=s.selectedBase,target_base=s.target;
 bool have_selected_dx=s.selected,sender_is_me=s.senderMe,terminal_signoff=s.terminal,m_zdebug=true;
 auto df=s.df; auto message=s.msg; Words message_words{s.payload};
 auto normalized_base=[](QString x){return x;};
 std::regex grid_regexp("^[A-Ra-r]{2}[0-9]{2}([A-Xa-x]{2})?$"),non_r_db_regexp("^[-+][0-9]{1,2}$");
 Check feature{s.enabled},ac{s.autoCall},cq{s.autoCQ},pounce{s.pounce},hold{s.hold}; Spin rx{s.previousTx},tx{s.previousTx}; Entry dx{s.selectedBase};
 struct Ui {Check *cb_autoCallFollowCallerTxFreq,*cbAutoCall,*cbAutoCQ,*cb_autoCallNext,*cbHoldTxFreq;Spin *TxFreqSpinBox,*RxFreqSpinBox;Entry *dxCallEntry;} u{&feature,&ac,&cq,&pounce,&hold,&tx,&rx,&dx};
 auto ui=&u; int processCalls=0;
 auto processMessage=[&](const Message&){processCalls++; if(!s.accept)return; m_QSOProgress=s.after; dx.val=s.wrongDx?QString("K4DDD"):s.caller;rx.val=s.wrongRx?s.df+20:s.df; if(s.holdAfter)hold.checked=true; if(s.transmittingAfter)m_transmitting=true;};
 auto log=[](const QString&){};
    // Do not alter eligibility, Hold Tx, or the normal processMessage path.
    auto const caller_base = normalized_base (hiscall);
    auto const last_logged_base = normalized_base (m_lastCall);
    auto const opening_exchange = message_words.value (4);
    bool const follow_caller_tx =
      ui->cb_autoCallFollowCallerTxFreq->isChecked ()
      && ui->cbAutoCall->isChecked () && !ui->cbAutoCQ->isChecked ()
      && !ui->cb_autoCallNext->isChecked () && !ui->cbHoldTxFreq->isChecked ()
      && (m_mode == "FT8" || m_mode == "FT4") && SpecOp::NONE == m_specOp
      && m_QSOProgress == CALLING && !m_transmitting && !m_tx_when_ready
      && !m_tune && !m_diskData && !m_bDoubleClicked
      && !last_logged_base.isEmpty () && !caller_base.isEmpty ()
      && caller_base != last_logged_base && Radio::is_callsign (hiscall)
      && (!have_selected_dx || selected_dx_base == last_logged_base)
      && sender_is_me && target_base == caller_base && caller_base != m_baseCall
      && message.isStandardMessage () && !message.isTX ()
      && !message.isLowConfidence () && !terminal_signoff
      && (opening_exchange.contains (grid_regexp)
          || opening_exchange.contains (non_r_db_regexp))
      && df >= ui->TxFreqSpinBox->minimum () && df <= ui->TxFreqSpinBox->maximum ()
      && df >= ui->RxFreqSpinBox->minimum () && df <= ui->RxFreqSpinBox->maximum ();

    auto process_automatic_response = [&] ()
      {
        processMessage (message);
        // Only move TX after processMessage has accepted the caller and
        // updated RX, but before the next transmit slot is armed by our caller.
        if (follow_caller_tx
            && (m_QSOProgress == REPORT || m_QSOProgress == ROGER_REPORT)
            && normalized_base (ui->dxCallEntry->text ()) == caller_base
            && ui->RxFreqSpinBox->value () == df
            && ui->cbAutoCall->isChecked () && !ui->cbAutoCQ->isChecked ()
            && !ui->cbHoldTxFreq->isChecked () && !m_transmitting
            && !m_tx_when_ready && !m_tune)
          {
            auto const old_tx = ui->TxFreqSpinBox->value ();
            if (old_tx != df)
              {
                ui->TxFreqSpinBox->setValue (df);
                if (m_zdebug) log (QString ("AutoCallFollowCallerTxFreq: caller=%1 previousTX=%2 newTX=%3 RX=%4")
                                  .arg (hiscall).arg (old_tx)
                                  .arg (ui->TxFreqSpinBox->value ()).arg (ui->RxFreqSpinBox->value ()));
              }
          }
      };


 process_automatic_response();
 return {tx.value(),tx.changes,processCalls};
}
int main(){
 int n=0;
 auto test=[&](const char*name,std::function<void(Scenario&)> configure,bool follow){
   Scenario s; configure(s); auto r=run(s);
   assert(r.processCalls==1);
   assert(r.tx==(follow?s.df:s.previousTx));
   assert(r.changes==(follow && s.df!=s.previousTx?1:0));
   std::cout<<"PASS "<<name<<"\n"; n++;
 };
 test("FT8 grid caller after logged QSO",[](auto&){},true);
 test("FT4 report caller",[](auto&s){s.mode="FT4";s.payload="-10";s.after=ROGER_REPORT;},true);
 test("prior logged DX still selected",[](auto&s){s.selected=true;s.selectedBase=s.last;},true);
 test("already same TX",[](auto&s){s.previousTx=s.df;},true);
 test("feature disabled",[](auto&s){s.enabled=false;},false);
 test("Hold Tx",[](auto&s){s.hold=true;},false);
 test("Auto Call off",[](auto&s){s.autoCall=false;},false);
 test("Auto CQ",[](auto&s){s.autoCQ=true;},false);
 test("pounce",[](auto&s){s.pounce=true;},false);
 test("special operation",[](auto&s){s.spec=SpecOp::HOUND;},false);
 test("FT2 excluded",[](auto&s){s.mode="FT2";},false);
 test("QSO active",[](auto&s){s.progress=REPORT;},false);
 test("transmitting",[](auto&s){s.transmitting=true;},false);
 test("PTT pending",[](auto&s){s.txReady=true;},false);
 test("tune",[](auto&s){s.tune=true;},false);
 test("disk playback",[](auto&s){s.disk=true;},false);
 test("manual double click",[](auto&s){s.doubleClick=true;},false);
 test("no logged QSO",[](auto&s){s.last="";},false);
 test("same prior caller",[](auto&s){s.caller=s.last;s.target=s.last;},false);
 test("different DX already selected",[](auto&s){s.selected=true;s.selectedBase="K4DDD";},false);
 test("not addressed to us",[](auto&s){s.senderMe=false;},false);
 test("wrong caller identity",[](auto&s){s.target="K4DDD";},false);
 test("non-standard message",[](auto&s){s.msg.standard=false;},false);
 test("TX decode",[](auto&s){s.msg.tx=true;},false);
 test("low confidence",[](auto&s){s.msg.low=true;},false);
 test("terminal signoff",[](auto&s){s.terminal=true;s.payload="RR73";},false);
 test("Roger report excluded",[](auto&s){s.payload="R-10";},false);
 test("offset below range",[](auto&s){s.df=100;},false);
 test("offset above range",[](auto&s){s.df=3500;},false);
 test("processMessage rejects",[](auto&s){s.accept=false;},false);
 test("processMessage chooses wrong DX",[](auto&s){s.wrongDx=true;},false);
 test("RX mismatch",[](auto&s){s.wrongRx=true;},false);
 test("Hold engaged during processing",[](auto&s){s.holdAfter=true;},false);
 test("TX begins during processing",[](auto&s){s.transmittingAfter=true;},false);
 std::cout<<"TOTAL "<<n<<" policy cases passed\n";
}
